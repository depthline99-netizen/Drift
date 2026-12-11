#include "engine/audio/analysis/AudioAssetAnalysis.h"

#include "engine/decode/readers/ClipReader.h"

#include <algorithm>
#include <limits>
#include <vector>

bool drift::AudioAssetAnalysis::analyzeFile(const QString &path, TimeUs durationUs,
                                             const QAtomicInt *cancel,
                                             const std::function<bool(double)> &progress,
                                             ::AudioBeatAnalysis *result, QString *error)
{
    const auto fail = [error](const QString &message) {
        if (error)
            *error = message;
        return false;
    };
    if (!result || path.isEmpty() || durationUs <= 0)
        return fail(QStringLiteral("Invalid audio source."));
    const double durationSeconds = double(durationUs) / kUsPerSecond;
    if (durationSeconds > kMaximumDurationSeconds)
        return fail(QStringLiteral("Audio analysis is limited to 5 minutes per source."));
    const qint64 expectedFrames = durationUs * kSampleRate / kUsPerSecond;
    if (expectedFrames < qint64(kSampleRate * ::AudioOnsets::kMinAnalysisSec)
        || expectedFrames > std::numeric_limits<int>::max())
        return fail(QStringLiteral("Audio source is too short or too long to analyse."));

    ClipReader reader;
    if (!reader.open(path) || !reader.hasAudio())
        return fail(QStringLiteral("The selected media has no readable audio stream."));

    std::vector<float> mono;
    mono.reserve(static_cast<size_t>(expectedFrames));
    std::vector<float> stereo(kBlockFrames * 2);
    qint64 position = 0;
    while (position < expectedFrames) {
        if (cancel && cancel->loadRelaxed() != 0)
            return fail(QStringLiteral("Audio analysis cancelled."));
        const int requested = int(std::min<qint64>(kBlockFrames, expectedFrames - position));
        const TimeUs sourceUs = position * kUsPerSecond / kSampleRate;
        const int decoded = reader.readAudioInterleaved(sourceUs, requested, kSampleRate,
                                                        stereo.data());
        // Some containers report the video duration slightly longer than the audio stream.
        // Treat an early stream end as normal only when enough audio was decoded to analyse.
        if (decoded <= 0)
            break;
        for (int i = 0; i < decoded; ++i)
            mono.push_back(0.5f * (stereo[size_t(i) * 2] + stereo[size_t(i) * 2 + 1]));
        position += decoded;
        if (progress && !progress(double(position) / double(expectedFrames)))
            return fail(QStringLiteral("Audio analysis cancelled."));
    }
    if (cancel && cancel->loadRelaxed() != 0)
        return fail(QStringLiteral("Audio analysis cancelled."));
    if (mono.size() < size_t(kSampleRate * ::AudioOnsets::kMinAnalysisSec))
        return fail(QStringLiteral("The audio stream is too short to analyse."));

    *result = ::AudioOnsets::analyze(mono.data(), int(mono.size()), kSampleRate, 0.0);
    if (progress)
        progress(1.0);
    return true;
}
