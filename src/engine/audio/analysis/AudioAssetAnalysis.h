#pragma once

#include "engine/audio/analysis/AudioOnsets.h"
#include "core/base/Time.h"

#include <QAtomicInt>
#include <QString>

#include <functional>

namespace drift {

// Decodes a media-bin file directly, without inserting it into the project timeline.
// The caller owns scheduling this blocking operation on a worker thread.
struct AudioAssetAnalysis
{
    static constexpr int kSampleRate = 22050;
    static constexpr int kBlockFrames = 4096;
    static constexpr double kMaximumDurationSeconds = 300.0;

    // Returns false for missing audio, decode errors, cancellation, or unsupported duration.
    // Progress is called with [0, 1]; returning false requests cancellation.
    static bool analyzeFile(const QString &path, TimeUs durationUs,
                            const QAtomicInt *cancel, const std::function<bool(double)> &progress,
                            ::AudioBeatAnalysis *result, QString *error = nullptr);
};

} // namespace drift
