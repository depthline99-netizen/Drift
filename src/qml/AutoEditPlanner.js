.pragma library

// Deterministic, offline edit-planning primitives. Inputs are measured features;
// this module does not decode media or claim semantic understanding.

function finite(value, fallback) {
    // Null and empty values mean "not measured", not a real numeric zero.
    if (value === null || value === undefined
            || (typeof value === "string" && value.trim() === ""))
        return fallback;
    var n = Number(value);
    return isFinite(n) ? n : fallback;
}

function clamp(value, low, high) {
    return Math.max(low, Math.min(high, value));
}

function mean(values, fallback) {
    if (!values.length)
        return fallback;
    var total = 0;
    for (var i = 0; i < values.length; ++i)
        total += values[i];
    return total / values.length;
}

function median(values, fallback) {
    if (!values.length)
        return fallback;
    var sorted = values.slice().sort(function(a, b) { return a - b; });
    var middle = Math.floor(sorted.length / 2);
    return sorted.length % 2 ? sorted[middle]
                             : (sorted[middle - 1] + sorted[middle]) / 2;
}

function featureValues(shots, key, minValue) {
    var result = [];
    for (var i = 0; i < shots.length; ++i) {
        var value = finite(shots[i][key], NaN);
        if (isFinite(value) && (minValue === undefined || value >= minValue))
            result.push(value);
    }
    return result;
}

// referenceShots: [{duration, brightness, contrast, motion, labels?}]
function createReferenceProfile(referenceShots, referenceOnsets) {
    var shots = (referenceShots || []).filter(function(shot) {
        return !!shot && typeof shot === "object";
    });
    var durations = featureValues(shots, "duration", 0.05);
    var brightnessValues = featureValues(shots, "brightness");
    var contrastValues = featureValues(shots, "contrast");
    var motionValues = featureValues(shots, "motion");
    if (!durations.length)
        return { valid: false, reason: "Reference has no measurable shot durations." };

    return {
        valid: true,
        shotCount: durations.length,
        shotDurations: durations.slice().sort(function(a, b) { return a - b; }),
        shotDurationsInOrder: shots.map(function(shot) {
            return finite(shot.duration, NaN);
        }).filter(function(value) { return isFinite(value) && value >= 0.05; }),
        shotProfiles: shots.map(function(shot) {
            return {
                duration: finite(shot.duration, NaN),
                brightness: finite(shot.brightness, NaN),
                contrast: finite(shot.contrast, NaN),
                motion: finite(shot.motion, NaN)
            };
        }).filter(function(profile) {
            return isFinite(profile.duration) && profile.duration >= 0.05;
        }),
        medianShotSeconds: median(durations, 2.5),
        meanShotSeconds: mean(durations, 2.5),
        brightness: mean(brightnessValues, 0.5),
        brightnessMeasured: brightnessValues.length > 0,
        contrast: mean(contrastValues, 0.5),
        contrastMeasured: contrastValues.length > 0,
        motion: mean(motionValues, 0.0),
        motionMeasured: motionValues.length > 0,
        labels: referenceObjectLabels(shots),
        audioInterval: medianOnsetInterval(referenceOnsets || [])
    };
}

function referenceObjectLabels(shots) {
    var counts = {};
    var total = 0;
    (shots || []).forEach(function(shot) {
        var seen = {};
        (shot.labels || []).forEach(function(label) {
            var key = String(label || "").trim().toLowerCase();
            if (!key || seen[key])
                return;
            seen[key] = true;
            counts[key] = (counts[key] || 0) + 1;
            total += 1;
        });
    });
    if (total === 0)
        return [];
    var minimum = Math.max(1, Math.ceil((shots || []).length * 0.2));
    return Object.keys(counts).filter(function(label) { return counts[label] >= minimum; })
        .sort(function(a, b) { return counts[b] - counts[a] || a.localeCompare(b); })
        .slice(0, 8);
}

function medianOnsetInterval(onsets) {
    var times = (onsets || []).map(function(item) {
        return finite(item.seconds, NaN);
    }).filter(function(value) { return isFinite(value) && value >= 0; }).sort(function(a, b) { return a - b; });
    var intervals = [];
    for (var i = 1; i < times.length; ++i) {
        var gap = times[i] - times[i - 1];
        if (gap >= 0.08 && gap <= 3.0)
            intervals.push(gap);
    }
    return median(intervals, NaN);
}

function durationDistributionSimilarity(duration, profile) {
    var referenceDurations = profile && profile.shotDurations
        ? profile.shotDurations : [];
    if (!referenceDurations.length)
        return similarity(duration, finite(profile && profile.medianShotSeconds, NaN),
                          Math.max(0.75, finite(profile && profile.medianShotSeconds, 2.5)));
    var best = 0;
    for (var i = 0; i < referenceDurations.length; ++i) {
        var referenceDuration = finite(referenceDurations[i], NaN);
        if (!isFinite(referenceDuration) || referenceDuration <= 0)
            continue;
        best = Math.max(best, similarity(duration, referenceDuration,
                                         Math.max(0.75, referenceDuration)));
    }
    return best;
}

function objectLabelSimilarity(referenceLabels, candidateLabels) {
    var reference = referenceLabels || [];
    var candidate = (candidateLabels || []).map(function(v) { return String(v || "").trim().toLowerCase(); })
        .filter(function(label) { return label.length > 0; });
    if (reference.length === 0 || candidate.length === 0)
        return 0.5; // neutral when optional object labels are unavailable
    var hits = 0;
    reference.forEach(function(label) { if (candidate.indexOf(label) >= 0) hits += 1; });
    return hits / Math.max(reference.length, candidate.length);
}

function similarity(a, b, tolerance) {
    if (!isFinite(a) || !isFinite(b))
        return 0.5;
    return clamp(1.0 - Math.abs(a - b) / Math.max(tolerance, Math.abs(b), 0.0001), 0, 1);
}

function referenceShotStyleScore(candidate, reference) {
    if (!candidate || !reference)
        return 0.5;
    var scores = [];
    var brightness = finite(reference.brightness, NaN);
    var contrast = finite(reference.contrast, NaN);
    var motion = finite(reference.motion, NaN);
    if (isFinite(brightness))
        scores.push(similarity(finite(candidate.brightness, NaN), brightness, 0.65));
    if (isFinite(contrast))
        scores.push(similarity(finite(candidate.contrast, NaN), contrast, 0.75));
    if (isFinite(motion))
        scores.push(similarity(finite(candidate.motion, NaN), motion, Math.max(0.5, motion)));
    return mean(scores, 0.5);
}

// Candidate fields: {assetId, start, end, duration, brightness, contrast,
// motion, blackRatio, blackFrameRatio, rating, labels, id}. Scores are inspectable 0..100.
function rankCandidates(profile, candidates, options) {
    if (!profile || !profile.valid)
        return [];
    var ranked = [];
    var input = candidates || [];

    for (var i = 0; i < input.length; ++i) {
        var shot = input[i];
        if (!shot || typeof shot !== "object")
            continue;
        var assetId = shot.assetId === null || shot.assetId === undefined
            ? "" : String(shot.assetId).trim();
        var start = finite(shot.start, NaN);
        var end = finite(shot.end, NaN);
        var duration = finite(shot.duration, end - start);
        var blackFrameValue = finite(shot.blackFrameRatio, NaN);
        var blackMeasured = isFinite(blackFrameValue);
        var blackFrameRatio = blackMeasured ? clamp(blackFrameValue, 0, 1) : 0;
        // Exclude only footage whose sampled frames are overwhelmingly full-frame black.
        // A high pixel-level blackRatio alone is not enough: intentionally dark scenes remain eligible.
        if (blackMeasured && blackFrameRatio >= 0.8)
            continue;
        if (!assetId || !isFinite(start) || !isFinite(end)
                || start < 0 || end <= start || duration <= 0)
            continue;

        // Match against the reference's full shot-length distribution, not only its median.
        // This preserves both short-cut and long-hold patterns from mixed-rhythm references.
        var durationScore = durationDistributionSimilarity(duration, profile);
        // Missing measurements on either side stay neutral; do not award a perfect
        // match merely because the candidate has no measurement for this feature.
        var candidateBrightness = finite(shot.brightness, NaN);
        var brightnessScore = isFinite(candidateBrightness) && profile.brightnessMeasured !== false
            ? similarity(candidateBrightness, profile.brightness, 0.65) : 0.5;
        var candidateContrast = finite(shot.contrast, NaN);
        var contrastScore = isFinite(candidateContrast) && profile.contrastMeasured !== false
            ? similarity(candidateContrast, profile.contrast, 0.75) : 0.5;
        var candidateMotion = finite(shot.motion, NaN);
        var motionScore = isFinite(candidateMotion) && profile.motionMeasured !== false
            ? similarity(candidateMotion, profile.motion, Math.max(0.5, profile.motion)) : 0.5;
        // No manual rating is supplied by the current Android scanner. Keep that component neutral
        // rather than quietly assigning every unrated shot an above-neutral 3/5.
        var qualityScore = clamp(finite(shot.rating, 2.5) / 5, 0, 1);
        // Missing black-frame measurements stay neutral; never treat unknown as clean footage.
        var blackScore = blackMeasured ? 1 - blackFrameRatio : 0.5;
        var objectScore = objectLabelSimilarity(profile.labels, shot.labels);
        var candidateAudioInterval = finite(shot.audioInterval, NaN);
        var audioMeasured = isFinite(profile.audioInterval) && isFinite(candidateAudioInterval);
        var audioScore = audioMeasured
            ? similarity(candidateAudioInterval, profile.audioInterval, Math.max(0.12, profile.audioInterval))
            : 0.5;

        // Object labels add a modest subject-continuity signal. If the optional model is
        // unavailable, the neutral score keeps the existing visual ranking behaviour.
        var visualScore = (
            durationScore * 0.289
            + brightnessScore * 0.1445
            + contrastScore * 0.102
            + motionScore * 0.119
            + qualityScore * 0.068
            + blackScore * 0.1275
            + objectScore * 0.15
        );
        // Audio contributes only when both the reference and this shot have enough
        // detected onsets to measure a median onset interval.
        var score = 100 * (audioMeasured ? visualScore * 0.9 + audioScore * 0.1 : visualScore);
        ranked.push({
            id: shot.id || (assetId + ":" + start.toFixed(3)),
            assetId: assetId,
            start: start,
            end: end,
            duration: duration,
            score: Math.round(score * 100) / 100,
            brightness: finite(shot.brightness, NaN),
            contrast: finite(shot.contrast, NaN),
            motion: finite(shot.motion, NaN),
            scoreParts: {
                duration: durationScore,
                brightness: brightnessScore,
                contrast: contrastScore,
                motion: motionScore,
                quality: qualityScore,
                blackFrameSafety: blackScore,
                objectLabels: objectScore,
                audioRhythm: audioScore,
                audioMeasured: audioMeasured
            }
        });
    }

    ranked.sort(function(a, b) {
        return b.score - a.score || a.assetId.localeCompare(b.assetId) || a.start - b.start;
    });
    return ranked;
}

// Greedy, deterministic selection. A source interval is never used twice.
// The output is an editable EDL; callers must map it to native timeline clips.
function buildEditDecisionList(rankedShots, options) {
    var opts = options || {};
    var referenceBeatPeriod = finite(opts.referenceBeatPeriod, NaN);
    var beatAlignmentEnabled = isFinite(referenceBeatPeriod)
        && referenceBeatPeriod >= 0.25 && referenceBeatPeriod <= 1.5;

    function nearestBeat(beats, target, low, high, tolerance) {
        var best = NaN;
        var distance = tolerance;
        for (var b = 0; b < (beats || []).length; ++b) {
            var beat = finite(beats[b], NaN);
            if (!isFinite(beat) || beat < low || beat > high)
                continue;
            var delta = Math.abs(beat - target);
            if (delta <= distance) {
                distance = delta;
                best = beat;
            }
        }
        return best;
    }
    var targetSeconds = finite(opts.targetSeconds, 30);
    var minShot = Math.max(0.25, finite(opts.minShotSeconds, 0.75));
    var maxShot = Math.max(minShot, finite(opts.maxShotSeconds, 6));
    var gap = Math.max(0, finite(opts.minimumSourceGapSeconds, 0.05));
    var referenceShotDurations = (opts.referenceShotDurations || []).map(function(value) {
        return finite(value, NaN);
    }).filter(function(value) { return isFinite(value) && value > 0; });
    var referenceShotProfiles = opts.referenceShotProfiles || [];
    if (targetSeconds <= 0)
        return { valid: false, reason: "Target duration must be greater than zero.", clips: [] };

    var selected = [];
    var used = {};
    var total = 0;
    // Work on a copy because each output cut can have a different reference duration.
    var shots = (rankedShots || []).slice();

    for (var i = 0; i < shots.length && total < targetSeconds; ++i) {
        var hasReferencePacing = referenceShotDurations.length > 0;
        var referenceDuration = hasReferencePacing
            ? clamp(referenceShotDurations[selected.length % referenceShotDurations.length],
                    minShot, maxShot)
            : maxShot;
        var referenceProfile = referenceShotProfiles.length
            ? referenceShotProfiles[selected.length % referenceShotProfiles.length]
            : null;

        // When reference pacing is available, prefer a strong visual match that also
        // contains enough source material for this particular cut length.
        if (referenceShotDurations.length) {
            var bestIndex = i;
            var bestSelectionScore = -Infinity;
            for (var candidateIndex = i; candidateIndex < shots.length; ++candidateIndex) {
                var candidate = shots[candidateIndex];
                if (!candidate || candidate.assetId === null || candidate.assetId === undefined
                        || String(candidate.assetId).trim() === "")
                    continue;
                var candidateStart = finite(candidate.start, NaN);
                var candidateEnd = finite(candidate.end, NaN);
                if (!isFinite(candidateStart) || !isFinite(candidateEnd)
                        || candidateStart < 0 || candidateEnd <= candidateStart)
                    continue;
                var candidateKey = String(candidate.assetId);
                var candidateIntervals = used[candidateKey] || [];
                var candidateOverlaps = false;
                for (var intervalIndex = 0; intervalIndex < candidateIntervals.length; ++intervalIndex) {
                    if (candidateStart < candidateIntervals[intervalIndex].end + gap
                            && candidateEnd > candidateIntervals[intervalIndex].start - gap) {
                        candidateOverlaps = true;
                        break;
                    }
                }
                if (candidateOverlaps)
                    continue;
                var candidateAvailable = candidateEnd - candidateStart;
                var durationAvailability = clamp(candidateAvailable / referenceDuration, 0, 1);
                var sequenceStyleFit = referenceProfile
                    ? referenceShotStyleScore(candidate, referenceProfile) : 0.5;
                var selectionScore = finite(candidate.score, 0) * 0.65
                    + durationAvailability * 15 + sequenceStyleFit * 20;
                if (selectionScore > bestSelectionScore) {
                    bestSelectionScore = selectionScore;
                    bestIndex = candidateIndex;
                }
            }
            if (bestIndex !== i) {
                var swap = shots[i];
                shots[i] = shots[bestIndex];
                shots[bestIndex] = swap;
            }
        }

        var shot = shots[i];
        if (!shot || shot.assetId === null || shot.assetId === undefined
                || String(shot.assetId).trim() === "")
            continue;
        var key = String(shot.assetId);
        var start = finite(shot.start, NaN);
        var end = finite(shot.end, NaN);
        if (!isFinite(start) || !isFinite(end) || start < 0 || end <= start)
            continue;

        var intervals = used[key] || [];
        var overlaps = false;
        for (var j = 0; j < intervals.length; ++j) {
            if (start < intervals[j].end + gap && end > intervals[j].start - gap) {
                overlaps = true;
                break;
            }
        }
        if (overlaps)
            continue;

        var remaining = targetSeconds - total;
        var available = end - start;
        // Follow the reference's original shot-length sequence where possible,
        // while respecting the user's target and the source scene's available range.
        var desiredTake = referenceDuration;
        var take = Math.min(available, maxShot, remaining, desiredTake);
        if (take < minShot && remaining > minShot)
            continue;
        if (take <= 0)
            continue;

        var sourceIn = start;
        var sourceOut = start + take;
        var beatAligned = false;
        var candidateBeats = shot.audioBeats || [];
        if (beatAlignmentEnabled && candidateBeats.length >= 2) {
            var snappedIn = nearestBeat(candidateBeats, start + referenceBeatPeriod * 0.5,
                                        start, Math.min(end, start + referenceBeatPeriod * 1.5),
                                        referenceBeatPeriod * 0.5);
            if (isFinite(snappedIn)) {
                var beatCount = Math.max(1, Math.round(take / referenceBeatPeriod));
                var desiredOut = snappedIn + beatCount * referenceBeatPeriod;
                var snappedOut = nearestBeat(candidateBeats, desiredOut,
                                             snappedIn + minShot,
                                             Math.min(end, snappedIn + maxShot),
                                             referenceBeatPeriod * 0.45);
                if (isFinite(snappedOut) && snappedOut - snappedIn <= remaining + 0.001) {
                    sourceIn = snappedIn;
                    sourceOut = snappedOut;
                    take = sourceOut - sourceIn;
                    beatAligned = take >= minShot && take <= maxShot + 0.001;
                }
            }
        }
        if (take < minShot && remaining > minShot)
            continue;
        if (take <= 0)
            continue;

        var clip = {
            order: selected.length,
            assetId: shot.assetId,
            sourceIn: sourceIn,
            sourceOut: sourceOut,
            duration: take,
            referenceDuration: hasReferencePacing ? referenceDuration : 0,
            durationMatchScore: hasReferencePacing
                ? similarity(take, referenceDuration, Math.max(0.5, referenceDuration))
                : 0,
            referenceStyleScore: referenceProfile
                ? referenceShotStyleScore(shot, referenceProfile) : 0,
            referenceStyleMeasured: !!referenceProfile,
            beatAligned: beatAligned,
            matchScore: shot.score,
            matchScoreParts: shot.scoreParts || ({})
        };
        selected.push(clip);
        intervals.push({ start: sourceIn, end: sourceOut });
        used[key] = intervals;
        total += take;
    }

    return {
        valid: selected.length > 0,
        complete: total >= targetSeconds - 0.001,
        targetSeconds: targetSeconds,
        actualSeconds: Math.round(total * 1000) / 1000,
        clips: selected,
        warning: total < targetSeconds - 0.001
            ? "Not enough unique usable footage to reach the requested duration."
            : ""
    };
}
