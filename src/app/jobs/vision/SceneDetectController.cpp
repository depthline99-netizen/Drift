#include "app/jobs/vision/SceneDetectController.h"

#include "app/editor/AppController.h"
#include "app/mcp/McpDetail.h"
#include "engine/audio/analysis/AudioAssetAnalysis.h"

#include "core/base/CacheRoot.h"

#include <QCryptographicHash>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QSaveFile>
#include <cmath>
#include <utility>

#include <QPointer>
#include <QSettings>
#include <QtConcurrent>

using drift::mcpdetail::sceneRowsFromAnalysis;

namespace {

constexpr int kAudioCacheSchema = 1;
constexpr int kMaximumAudioCacheEntries = 128;

QString audioCachePath(const QString &mediaPath, drift::TimeUs duration)
{
    const QFileInfo info(mediaPath);
    if (!info.exists() || !info.isFile() || !info.isReadable())
        return {};
    QCryptographicHash hash(QCryptographicHash::Sha256);
    hash.addData(info.absoluteFilePath().toUtf8());
    hash.addData("\0", 1);
    hash.addData(QByteArray::number(info.size()));
    hash.addData("\0", 1);
    hash.addData(QByteArray::number(info.lastModified().toMSecsSinceEpoch()));
    hash.addData("\0", 1);
    hash.addData(QByteArray::number(duration));
    hash.addData("\0", 1);
    hash.addData(QByteArray::number(kAudioCacheSchema));
    const QString directory = QDir(drift::cacheRoot()).filePath(QStringLiteral("audio-analysis"));
    return QDir(directory).filePath(QString::fromLatin1(hash.result().toHex()) + QStringLiteral(".json"));
}

bool loadAudioCache(const QString &cachePath, double durationSeconds, ::AudioBeatAnalysis *analysis)
{
    if (cachePath.isEmpty() || !analysis)
        return false;
    QFile file(cachePath);
    if (!file.open(QIODevice::ReadOnly))
        return false;
    QJsonParseError parseError;
    const QJsonDocument document = QJsonDocument::fromJson(file.readAll(), &parseError);
    if (parseError.error != QJsonParseError::NoError || !document.isObject())
        return false;
    const QJsonObject root = document.object();
    if (root.value(QStringLiteral("schema")).toInt(-1) != kAudioCacheSchema)
        return false;
    ::AudioBeatAnalysis cached;
    const QJsonArray onsetArray = root.value(QStringLiteral("onsets")).toArray();
    const QJsonArray beatArray = root.value(QStringLiteral("beats")).toArray();
    double previousOnset = -1.0;
    for (const QJsonValue &value : onsetArray) {
        if (!value.isObject())
            return false;
        const QJsonObject item = value.toObject();
        const double seconds = item.value(QStringLiteral("seconds")).toDouble(-1.0);
        const double strength = item.value(QStringLiteral("strength")).toDouble(-1.0);
        if (!std::isfinite(seconds) || seconds < previousOnset || seconds < 0.0
            || seconds > durationSeconds + 1.0 || !std::isfinite(strength)
            || strength < 0.0 || strength > 1.0)
            return false;
        previousOnset = seconds;
        cached.onsets.append({seconds, float(strength)});
    }
    double previousBeat = -1.0;
    for (const QJsonValue &value : beatArray) {
        const double beat = value.toDouble(-1.0);
        if (!std::isfinite(beat) || beat < previousBeat || beat < 0.0
            || beat > durationSeconds + 1.0)
            return false;
        previousBeat = beat;
        cached.beats.append(beat);
    }
    cached.bpm = root.value(QStringLiteral("bpm")).toDouble(0.0);
    cached.confidence = root.value(QStringLiteral("confidence")).toDouble(0.0);
    if (!std::isfinite(cached.bpm) || cached.bpm < 0.0
        || !std::isfinite(cached.confidence) || cached.confidence < 0.0
        || cached.confidence > 1.0)
        return false;
    cached.beatsPerBar = root.value(QStringLiteral("beatsPerBar")).toInt(4);
    cached.firstDownbeat = root.value(QStringLiteral("firstDownbeat")).toInt(0);
    *analysis = std::move(cached);
    file.setFileTime(QDateTime::currentDateTime(), QFileDevice::FileModificationTime);
    return true;
}

void saveAudioCache(const QString &cachePath, const ::AudioBeatAnalysis &analysis)
{
    if (cachePath.isEmpty())
        return;
    QJsonArray onsets;
    for (const ::AudioOnset &onset : analysis.onsets)
        onsets.append(QJsonObject{{QStringLiteral("seconds"), onset.seconds},
                                  {QStringLiteral("strength"), double(onset.strength)}});
    QJsonArray beats;
    for (double beat : analysis.beats)
        beats.append(beat);
    const QJsonObject root{
        {QStringLiteral("schema"), kAudioCacheSchema},
        {QStringLiteral("onsets"), onsets},
        {QStringLiteral("beats"), beats},
        {QStringLiteral("bpm"), analysis.bpm},
        {QStringLiteral("confidence"), analysis.confidence},
        {QStringLiteral("beatsPerBar"), analysis.beatsPerBar},
        {QStringLiteral("firstDownbeat"), analysis.firstDownbeat}
    };
    const QFileInfo info(cachePath);
    if (!QDir().mkpath(info.absolutePath()))
        return;
    QSaveFile file(cachePath);
    if (!file.open(QIODevice::WriteOnly))
        return;
    file.write(QJsonDocument(root).toJson(QJsonDocument::Compact));
    if (!file.commit())
        return;

    // Keep this analysis cache bounded on phones with limited free storage.
    QDir directory(info.absolutePath());
    const QFileInfoList entries = directory.entryInfoList(
        {QStringLiteral("*.json")}, QDir::Files, QDir::Time | QDir::Reversed);
    for (int i = 0; i < entries.size() - kMaximumAudioCacheEntries; ++i)
        QFile::remove(entries.at(i).absoluteFilePath());
}

} // namespace


SceneDetectController::SceneDetectController(AppController *app, QObject *parent)
    : QObject(parent)
    , m_app(app)
{
}

double SceneDetectController::threshold() const
{
    return QSettings()
        .value(QStringLiteral("scenes/threshold"), drift::SceneDetectOptions{}.threshold)
        .toDouble();
}

void SceneDetectController::setThreshold(double threshold)
{
    QSettings().setValue(QStringLiteral("scenes/threshold"), qBound(4.0, threshold, 100.0));
}

void SceneDetectController::cancel()
{
    m_sceneDetectCancel.storeRelaxed(1);
    if (m_assetDetectCancel)
        m_assetDetectCancel->storeRelaxed(1);
    if (m_audioAssetCancel)
        m_audioAssetCancel->storeRelaxed(1);
}

void SceneDetectController::detectAsset(const QString &assetId, double minSceneSeconds,
                                        bool withObjects)
{
    if (m_sceneDetecting) {
        m_app->setLastMessage(tr("Already looking for scenes"), QStringLiteral("warning"));
        return;
    }
    if (m_audioAssetCancel) {
        m_app->setLastMessage(tr("Wait for audio analysis to finish first"), QStringLiteral("warning"));
        return;
    }
    const drift::MediaAsset *asset = m_app->m_project.asset(assetId);
    if (!asset || asset->kind != drift::MediaKind::Video || asset->path.isEmpty()
        || asset->durationUs <= 0) {
        emit finished(false, tr("Choose an imported video reference first"));
        return;
    }

    m_sceneDetectCancel.storeRelaxed(0);
    m_assetDetectCancel = QSharedPointer<QAtomicInt>::create(0);
    m_sceneDetectProgress = 0.0;
    emit progressChanged();
    m_sceneDetectStatus = tr("Getting reference ready…");
    emit statusChanged();
    m_sceneDetecting = true;
    emit detectingChanged();
    const quint64 generation = ++m_sceneGeneration;
    const QString path = asset->path;
    const int rotation = drift::rotationCorrectionOf(*asset);
    const drift::TimeUs duration = asset->durationUs;
    const auto cancel = m_assetDetectCancel;

    detectSource(path, rotation, 0, duration, minSceneSeconds, threshold(), cancel,
        [this, generation](double fraction, const QString &status) {
            if (generation != m_sceneGeneration)
                return;
            m_sceneDetectProgress = fraction;
            emit progressChanged();
            if (!status.isEmpty() && status != m_sceneDetectStatus) {
                m_sceneDetectStatus = status;
                emit statusChanged();
            }
        },
        [this, generation, assetId, path, rotation, cancel](
            bool ok, const drift::SceneAnalysis &analysis, const QString &error) {
            if (generation != m_sceneGeneration)
                return;
            m_assetDetectCancel.clear();
            m_sceneDetecting = false;
            emit detectingChanged();
            m_sceneDetectProgress = ok ? 1.0 : 0.0;
            emit progressChanged();
            m_sceneDetectStatus = ok ? tr("Done") : error;
            emit statusChanged();
            if (ok) {
                m_referenceScenes = sceneRowsFromAnalysis(analysis);
                m_referenceAssetId = assetId;
                emit referenceListChanged();
                m_app->setLastMessage(tr("Analysed reference: %n scene(s)", nullptr,
                                          int(analysis.scenes.size())));
            } else if (!error.isEmpty()) {
                m_app->setLastMessage(error, QStringLiteral("error"));
            }
            emit finished(ok, error);
        }, withObjects);
}


void SceneDetectController::analyzeAssetAudio(const QString &assetId)
{
    if (m_sceneDetecting) {
        m_app->setLastMessage(tr("Wait for video analysis to finish first"), QStringLiteral("warning"));
        return;
    }
    if (m_audioAssetCancel) {
        m_app->setLastMessage(tr("Audio analysis is already running"), QStringLiteral("warning"));
        return;
    }
    const drift::MediaAsset *asset = m_app->m_project.asset(assetId);
    if (!asset || asset->path.isEmpty() || asset->durationUs <= 0) {
        emit assetAudioAnalysisFinished(assetId, {}, {}, 0.0, 0.0, false,
                                        tr("Choose an imported media asset first"));
        return;
    }

    m_audioAssetCancel = QSharedPointer<QAtomicInt>::create(0);
    m_audioAnalyzing = true;
    m_audioProgress = 0.0;
    emit audioAnalysisProgressChanged();
    const auto cancel = m_audioAssetCancel;
    const quint64 generation = ++m_audioGeneration;
    const QString path = asset->path;
    const drift::TimeUs duration = asset->durationUs;
    QPointer<SceneDetectController> self(this);
    (void)QtConcurrent::run([self, assetId, path, duration, cancel, generation]() {
        ::AudioBeatAnalysis analysis;
        QString error;
        const QString cachePath = audioCachePath(path, duration);
        bool ok = loadAudioCache(cachePath, double(duration) / drift::kUsPerSecond, &analysis);
        if (!ok && cancel->loadRelaxed() == 0) {
            ok = drift::AudioAssetAnalysis::analyzeFile(
                path, duration, cancel.data(),
                [self, generation, cancel](double fraction) {
                    if (!self || cancel->loadRelaxed() != 0)
                        return false;
                    QMetaObject::invokeMethod(self, [self, generation, fraction]() {
                        if (self && generation == self->m_audioGeneration) {
                            self->m_audioProgress = fraction;
                            emit self->audioAnalysisProgressChanged();
                        }
                    }, Qt::QueuedConnection);
                    return cancel->loadRelaxed() == 0;
                }, &analysis, &error);
            if (ok && cancel->loadRelaxed() == 0)
                saveAudioCache(cachePath, analysis);
        } else if (ok) {
            error = QStringLiteral("Loaded saved audio analysis");
        }
        if (cancel->loadRelaxed() != 0) {
            ok = false;
            error = QStringLiteral("Audio analysis cancelled.");
        }

        QVariantList onsets;
        QVariantList beats;
        if (ok) {
            for (const ::AudioOnset &onset : analysis.onsets)
                onsets.append(QVariantMap{{QStringLiteral("seconds"), onset.seconds},
                                          {QStringLiteral("strength"), onset.strength}});
            for (double beat : analysis.beats)
                beats.append(beat);
        }
        if (!self)
            return;
        QMetaObject::invokeMethod(self, [self, assetId, generation, cancel, onsets, beats, analysis, ok, error]() mutable {
            if (!self || generation != self->m_audioGeneration)
                return;
            // Honour a cancellation requested after the worker finished decoding but before
            // this queued completion reaches the controller thread.
            if (cancel->loadRelaxed() != 0) {
                ok = false;
                error = QStringLiteral("Audio analysis cancelled.");
                onsets.clear();
                beats.clear();
            }
            self->m_audioAssetCancel.clear();
            self->m_audioAnalyzing = false;
            self->m_audioProgress = ok ? 1.0 : 0.0;
            emit self->audioAnalysisProgressChanged();
            self->emit assetAudioAnalysisFinished(assetId, onsets, beats, analysis.bpm,
                                                  analysis.confidence, ok, error);
        }, Qt::QueuedConnection);
    });
}

void SceneDetectController::clear()
{
    if (m_scenes.isEmpty() && m_sceneClipId.isEmpty())
        return;
    m_scenes.clear();
    m_sceneClipId.clear();
    m_sceneClipPath.clear();
    emit listChanged();
}

void SceneDetectController::seekTo(int sceneIndex)
{
    if (sceneIndex < 0 || sceneIndex >= m_scenes.size())
        return;

    // Resolved by id, not index: the analysis outlives any number of timeline edits.
    for (const drift::Track &track : m_app->m_project.tracks()) {
        for (const drift::Clip &clip : track.clips) {
            if (clip.id != m_sceneClipId)
                continue;

            const QVariantMap scene = m_scenes.at(sceneIndex).toMap();
            const drift::TimeUs sourceUs =
                drift::secondsToUs(scene.value(QStringLiteral("sourceStart")).toDouble());
            // Scenes are in source time. Speed and reverse mean the clip's own mapping is the
            // only thing that knows where that lands on the timeline.
            const drift::TimeUs span = clip.sourceSpanUs();
            if (span <= 0)
                return;
            const double through = double(sourceUs - clip.srcIn) / double(span);
            const drift::TimeUs at =
                clip.timelineStart
                + drift::TimeUs(qBound(0.0, through, 1.0) * double(clip.timelineDuration));
            m_app->setPlayheadUs(clip.reverse ? clip.timelineStart + clip.timelineDuration
                                             - (at - clip.timelineStart)
                                       : at);
            return;
        }
    }
}


void SceneDetectController::applySceneAnalysis(const drift::SceneAnalysis &analysis,
                                               const QString &clipId, const QString &clipPath,
                                               int rotationCorrection)
{
    const QVariantList rows = sceneRowsFromAnalysis(analysis);
    m_scenes = rows;
    m_sceneClipId = clipId;
    m_sceneClipPath = clipPath;
    m_sceneClipRotationCorrection = rotationCorrection;
    emit listChanged();
}

drift::SceneDetectRequest SceneDetectController::sceneRequestFor(const drift::Clip &clip,
                                                                 bool withObjects,
                                                                 double minSceneSeconds) const
{
    drift::SceneDetectRequest request;
    request.path = clip.path;
    request.rotationCorrection = clip.rotationCorrection;
    request.sourceIn = clip.srcIn;
    request.sourceOut = clip.srcOut;
    request.options.threshold = threshold();
    request.options.detectObjects = withObjects && m_app->objectDetectionAvailable();
    if (minSceneSeconds > 0.0)
        request.options.minSceneSeconds = minSceneSeconds;
    return request;
}

void SceneDetectController::detectSource(
    const QString &path, int rotationCorrection, drift::TimeUs sourceIn, drift::TimeUs sourceOut,
    double minSceneSeconds, double threshold, const QSharedPointer<QAtomicInt> &cancel,
    const std::function<void(double, const QString &)> &progress,
    const std::function<void(bool, const drift::SceneAnalysis &, const QString &)> &done,
    bool withObjects)
{
    drift::SceneDetectRequest request;
    request.path = path;
    request.rotationCorrection = rotationCorrection;
    request.sourceIn = sourceIn;
    request.sourceOut = sourceOut;
    request.options.threshold = threshold > 0.0 ? threshold : this->threshold();
    request.options.detectObjects = withObjects && m_app->objectDetectionAvailable();
    if (minSceneSeconds > 0.0)
        request.options.minSceneSeconds = minSceneSeconds;

    drift::SceneAnalysis cached;
    if (drift::loadCachedAnalysis(request, &cached)) {
        done(true, cached, QString());
        return;
    }

    m_app->setPlaying(false);
    QPointer<SceneDetectController> self(this);
    (void)QtConcurrent::run([self, request, cancel, progress, done]() {
        QString error;
        const drift::SceneAnalysis analysis = drift::detectScenes(
            request,
            [&](double fraction, const QString &status) {
                if (cancel->loadRelaxed() != 0)
                    return false;
                QMetaObject::invokeMethod(
                    self.data(),
                    [self, progress, fraction, status]() {
                        if (self)
                            progress(fraction, status);
                    },
                    Qt::QueuedConnection);
                return true;
            },
            &error);
        const bool cancelled = cancel->loadRelaxed() != 0;
        if (!analysis.isEmpty() && !cancelled)
            drift::storeCachedAnalysis(request, analysis);
        QMetaObject::invokeMethod(
            self.data(),
            [self, done, analysis, cancelled, error]() {
                if (!self)
                    return;
                const bool ok = !analysis.isEmpty() && !cancelled;
                done(ok, analysis, cancelled ? QString() : error);
            },
            Qt::QueuedConnection);
    });
}

void SceneDetectController::detect(int trackIndex, int clipIndex, bool withObjects,
                                   double minSceneSeconds)
{
    if (m_audioAssetCancel) {
        m_app->setLastMessage(tr("Wait for audio analysis to finish first"), QStringLiteral("warning"));
        return;
    }
    if (m_sceneDetecting) {
        m_app->setLastMessage(tr("Already looking for scenes"), QStringLiteral("warning"));
        return;
    }
    if (trackIndex < 0 || trackIndex >= m_app->m_project.tracks().size())
        return;
    const drift::Track &track = m_app->m_project.tracks().at(trackIndex);
    if (clipIndex < 0 || clipIndex >= track.clips.size())
        return;

    const drift::Clip clip = track.clips.at(clipIndex);
    if (clip.type != drift::ClipType::Video) {
        m_app->setLastMessage(tr("Select a video clip to find scenes in"), QStringLiteral("warning"));
        return;
    }
    if (clip.path.isEmpty() || clip.srcOut <= clip.srcIn) {
        m_app->setLastMessage(tr("Clip has no video to scan"), QStringLiteral("warning"));
        return;
    }

    const drift::SceneDetectRequest request =
        sceneRequestFor(clip, withObjects, minSceneSeconds);

    // A cached analysis is the common case once a clip has been scanned, and it costs a file
    // read rather than a decode pass — so it is worth checking before disturbing playback.
    drift::SceneAnalysis cached;
    if (drift::loadCachedAnalysis(request, &cached)
        && (!withObjects || cached.objectsScanned)) {
        applySceneAnalysis(cached, clip.id, clip.path, clip.rotationCorrection);
        m_app->setLastMessage(tr("Found %n scene(s)", nullptr, int(cached.scenes.size())));
        emit finished(true, QString());
        return;
    }

    // Same reason as the export, segmentation and face jobs: playback would drive the decode
    // pool from a second thread while this job walks it frame by frame.
    m_app->setPlaying(false);

    m_sceneDetectCancel.storeRelaxed(0);
    m_sceneDetectProgress = 0.0;
    emit progressChanged();
    m_sceneDetectStatus = tr("Getting ready…");
    emit statusChanged();
    m_sceneDetecting = true;
    emit detectingChanged();
    m_app->setLastMessage(tr("Looking for scenes…"));

    // Resolved by id at the end rather than by index: the timeline can be edited while the
    // job runs, and a stale index would attach the analysis to the wrong clip.
    const QString clipId = clip.id;
    const QString clipPath = clip.path;
    const int rotationCorrection = clip.rotationCorrection;
    const quint64 generation = ++m_sceneGeneration;

    (void)QtConcurrent::run([this, request, clipId, clipPath, rotationCorrection, generation]() {
        auto setProgress = [this, generation](double fraction, const QString &status) {
            QMetaObject::invokeMethod(
                this,
                [this, fraction, status, generation]() {
                    if (generation != m_sceneGeneration)
                        return;
                    m_sceneDetectProgress = fraction;
                    emit progressChanged();
                    if (!status.isEmpty() && status != m_sceneDetectStatus) {
                        m_sceneDetectStatus = status;
                        emit statusChanged();
                    }
                },
                Qt::QueuedConnection);
        };

        auto finish = [this, clipId, clipPath, rotationCorrection, generation](
                          bool ok, const QString &message, const drift::SceneAnalysis &analysis) {
            QMetaObject::invokeMethod(
                this,
                [this, ok, message, analysis, clipId, clipPath, rotationCorrection, generation]() {
                    if (generation != m_sceneGeneration)
                        return; // superseded by a newer scan; this result is for nobody
                    m_sceneDetecting = false;
                    emit detectingChanged();
                    m_sceneDetectProgress = ok ? 1.0 : 0.0;
                    emit progressChanged();
                    m_sceneDetectStatus = ok ? tr("Done") : message;
                    emit statusChanged();
                    if (!ok) {
                        if (!message.isEmpty())
                            m_app->setLastMessage(message, QStringLiteral("error"));
                        emit finished(false, message);
                        return;
                    }
                    applySceneAnalysis(analysis, clipId, clipPath, rotationCorrection);
                    m_app->setLastMessage(tr("Found %n scene(s)", nullptr, int(analysis.scenes.size())));
                    emit finished(true, QString());
                },
                Qt::QueuedConnection);
        };

        QString error;
        const drift::SceneAnalysis analysis = drift::detectScenes(
            request,
            [&](double fraction, const QString &status) {
                if (m_sceneDetectCancel.loadRelaxed() != 0)
                    return false;
                setProgress(fraction, status);
                return true;
            },
            &error);

        if (analysis.isEmpty()) {
            const bool cancelled = m_sceneDetectCancel.loadRelaxed() != 0;
            finish(false, cancelled ? tr("Scene detection cancelled") : error, {});
            return;
        }

        drift::storeCachedAnalysis(request, analysis);
        finish(true, QString(), analysis);
    });
}



#include "moc_SceneDetectController.cpp"

double SceneDetectController::sourceToTimeline(const drift::Clip &clip, double sourceSeconds)
{
    const drift::TimeUs span = clip.sourceSpanUs();
    if (span <= 0)
        return drift::usToSeconds(clip.timelineStart);

    const double through =
        qBound(0.0, double(drift::secondsToUs(sourceSeconds) - clip.srcIn) / double(span), 1.0);
    const double offset = (clip.reverse ? 1.0 - through : through)
                          * drift::usToSeconds(clip.timelineDuration);
    return drift::usToSeconds(clip.timelineStart) + offset;
}

bool SceneDetectController::sceneMatches(const QVariantMap &scene, const QString &label, double minScore)
{
    if (scene.value(QStringLiteral("score")).toDouble() < minScore)
        return false;
    if (label.isEmpty())
        return true;
    return scene.value(QStringLiteral("labels")).toStringList().contains(label, Qt::CaseInsensitive);
}

QList<double> SceneDetectController::cutTimes(double minScore, const QString &label) const
{
    if (m_scenes.isEmpty())
        return {};

    const drift::Clip *clip = nullptr;
    for (const drift::Track &track : m_app->m_project.tracks()) {
        for (const drift::Clip &candidate : track.clips) {
            if (candidate.id == m_sceneClipId) {
                clip = &candidate;
                break;
            }
        }
    }
    if (!clip)
        return {};

    QList<double> times;
    for (const QVariant &value : m_scenes) {
        const QVariantMap scene = value.toMap();
        // Scene 0 opens at the clip's own start, which is not a cut.
        if (scene.value(QStringLiteral("index")).toInt() == 0)
            continue;
        if (!sceneMatches(scene, label, minScore))
            continue;
        times.append(sourceToTimeline(*clip, scene.value(QStringLiteral("sourceStart")).toDouble()));
    }
    // Reverse playback maps later source times to earlier timeline ones.
    std::sort(times.begin(), times.end());
    return times;
}

QVariantMap SceneDetectController::splitClipAtScenes(int trackIndex, int clipIndex, double minScore,
                                                     const QString &label, double minGap)
{
    // Read the boundaries before touching anything. Unlike beats the analysis survives edits,
    // but the times are relative to the clip being cut, and each cut renumbers what follows.
    const QList<double> times = cutTimes(minScore, label);
    if (times.isEmpty()) {
        return QVariantMap{{QStringLiteral("error"), QStringLiteral("not_found")},
                           {QStringLiteral("message"),
                            QStringLiteral("No scene analysis for that clip — call detect_scenes first")}};
    }
    return m_app->splitClipAtTimes(trackIndex, clipIndex, times, qMax(0.0, minGap),
                                   QStringLiteral("Split on scenes"),
                                   QStringLiteral("No scene boundaries fall inside that clip"));
}

int SceneDetectController::bookmarkScenes(double minScore, const QString &label,
                                          const QString &labelPrefix)
{
    return m_app->addBookmarksAtTimes(cutTimes(minScore, label), 0.0, 0.0, false, labelPrefix,
                                      QStringLiteral("Bookmark scenes"));
}

void SceneDetectController::splitAtScenes(int trackIndex, int clipIndex)
{
    const QVariantMap result = splitClipAtScenes(trackIndex, clipIndex, 0.0, {}, 0.1);
    if (result.contains(QStringLiteral("error"))) {
        m_app->setLastMessage(tr("No scene cuts fall inside this clip"), QStringLiteral("warning"));
        return;
    }
    m_app->setLastMessage(tr("Split into %n scene(s)", nullptr, result.value(QStringLiteral("clips")).toList().size()));
}

void SceneDetectController::addMarkersAtScenes()
{
    const int added = bookmarkScenes(0.0, {}, tr("Scene"));
    if (added > 0)
        m_app->setLastMessage(tr("Added %n marker(s)", nullptr, added));
    else
        m_app->setLastMessage(tr("No new markers to add"), QStringLiteral("warning"));
}
