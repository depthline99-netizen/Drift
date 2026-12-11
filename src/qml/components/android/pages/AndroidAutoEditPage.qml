import QtQuick
import QtQuick.Controls.Basic
import Drift
import "../../../AutoEditPlanner.js" as Planner

// Offline shot-planning MVP. It consumes measured scene features, builds a non-destructive
// EDL, and can apply the result to a fresh native timeline track.
Item {
    id: root
    property var scaffold: null
    property int trackIndex: -1
    property int clipIndex: -1
    property var rankedShots: []
    property var editPlan: ({})
    property string message: qsTr("Choose an imported reference video to analyse its editing structure.")
    readonly property string analyzedReferenceAssetId: EditorState.scenes.referenceAssetId
    property string selectedReferenceAssetId: ""
    property bool batchScanning: false
    property bool batchCancelRequested: false
    property int batchIndex: 0
    property int batchFailedCount: 0
    property var batchQueue: []
    property var batchResults: []
    property var referenceShots: []
    property var referenceAudioAnalysis: null
    property bool batchAudioScanning: false
    property int audioBatchIndex: 0
    property int batchAudioFailedCount: 0
    property var batchAudioResults: []
    property var referenceAssets: {
        void AssetLibrary.count
        var rows = []
        for (var i = 0; i < AssetLibrary.count; ++i) {
            var asset = AssetLibrary.assetAt(i)
            if (asset.kind === "video")
                rows.push({ id: asset.id, name: asset.name })
        }
        return rows
    }

    readonly property var scenes: EditorState.scenes.list
    readonly property bool hasScenesForSelection: EditorState.scenes.clipId !== ""
        && EditorState.scenes.clipId === (EditorState.clipAt(trackIndex, clipIndex)?.id || "")

    function measuredValue(value) {
        if (value === null || value === undefined
                || (typeof value === "string" && value.trim() === ""))
            return NaN
        var number = Number(value)
        return isFinite(number) ? number : NaN
    }

    function startBatchAnalysis() {
        batchCancelRequested = false
        batchQueue = referenceAssets.filter(function(asset) { return asset.id !== selectedReferenceAssetId })
        batchResults = []
        batchFailedCount = 0
        batchAudioResults = []
        batchAudioFailedCount = 0
        batchAudioScanning = false
        audioBatchIndex = 0
        batchIndex = 0
        if (batchQueue.length === 0) {
            message = qsTr("Import at least one raw-footage video besides the reference.")
            return
        }
        batchScanning = true
        scanNextBatchAsset()
    }

    function scanNextBatchAsset() {
        if (batchCancelRequested) {
            batchScanning = false
            batchQueue = []
            message = qsTr("Raw-footage analysis cancelled.")
            return
        }
        if (batchIndex >= batchQueue.length) {
            message = batchFailedCount > 0
                ? qsTr("Raw-footage analysis complete: %1 succeeded, %2 failed, out of %3 videos.")
                    .arg(batchResults.length).arg(batchFailedCount).arg(batchQueue.length)
                : qsTr("Raw-footage video analysis complete: %1 videos succeeded.")
                    .arg(batchResults.length)
            // Only analyse audio for videos whose visual scene scan succeeded.
            batchQueue = batchResults.map(function(item) {
                return { id: item.assetId, name: item.name }
            })
            batchAudioScanning = true
            audioBatchIndex = 0
            scanNextAudioAsset()
            return
        }
        message = qsTr("Analysing raw footage %1 of %2: %3")
            .arg(batchIndex + 1).arg(batchQueue.length).arg(batchQueue[batchIndex].name)
        EditorState.scenes.detectAsset(batchQueue[batchIndex].id, 0, true)
    }

    function scanNextAudioAsset() {
        if (batchCancelRequested) {
            batchAudioScanning = false
            batchScanning = false
            batchQueue = []
            message = qsTr("Raw-footage audio analysis cancelled.")
            return
        }
        if (audioBatchIndex >= batchQueue.length) {
            batchAudioScanning = false
            batchScanning = false
            message = qsTr("Footage analysis complete: %1 videos scanned; %2 video scans failed; audio rhythm measured for %3; %4 audio analyses failed.")
                .arg(batchResults.length).arg(batchFailedCount)
                .arg(batchAudioResults.length).arg(batchAudioFailedCount)
            return
        }
        message = qsTr("Analysing footage audio %1 of %2: %3")
            .arg(audioBatchIndex + 1).arg(batchQueue.length).arg(batchQueue[audioBatchIndex].name)
        EditorState.scenes.analyzeAssetAudio(batchQueue[audioBatchIndex].id)
    }

    function cancelBatchAnalysis() {
        if (!batchScanning)
            return
        batchCancelRequested = true
        EditorState.scenes.cancel()
    }

    function candidateAudioInterval(assetId, start, end) {
        var result = null
        for (var i = 0; i < batchAudioResults.length; ++i) {
            if (batchAudioResults[i].assetId === assetId) {
                result = batchAudioResults[i]
                break
            }
        }
        if (!result || !result.onsets || result.onsets.length < 2)
            return NaN
        var times = result.onsets.map(function(item) { return Number(item.seconds) })
            .filter(function(value) { return isFinite(value) && value >= start && value <= end })
            .sort(function(a, b) { return a - b })
        var gaps = []
        for (var j = 1; j < times.length; ++j) {
            var gap = times[j] - times[j - 1]
            if (gap >= 0.08 && gap <= 3.0)
                gaps.push(gap)
        }
        return Planner.median(gaps, NaN)
    }

    function candidateAudioBeats(assetId, start, end) {
        for (var i = 0; i < batchAudioResults.length; ++i) {
            var result = batchAudioResults[i]
            if (result.assetId !== assetId || !result.beats)
                continue
            return result.beats.map(function(value) { return Number(value) })
                .filter(function(value) { return isFinite(value) && value >= start && value <= end })
        }
        return []
    }

    function referenceBeatPeriod() {
        if (!referenceAudioAnalysis || !referenceAudioAnalysis.beats
                || referenceAudioAnalysis.beats.length < 2)
            return NaN
        var beats = referenceAudioAnalysis.beats.map(function(value) { return Number(value) })
            .filter(function(value) { return isFinite(value) })
            .sort(function(a, b) { return a - b })
        var intervals = []
        for (var i = 1; i < beats.length; ++i) {
            var gap = beats[i] - beats[i - 1]
            if (gap >= 0.25 && gap <= 1.5)
                intervals.push(gap)
        }
        return Planner.median(intervals, NaN)
    }

    function generateReferenceMatch() {
        if (referenceShots.length === 0 || batchResults.length === 0) {
            message = qsTr("Analyse the reference and raw footage first.")
            return
        }

        var referenceMeasurements = referenceShots.map(function(row) {
            return {
                duration: Number(row.duration) || 0,
                motion: measuredValue(row.motion),
                brightness: measuredValue(row.brightness),
                contrast: measuredValue(row.contrast),
                labels: row.labels || []
            }
        })
        var profile = Planner.createReferenceProfile(referenceMeasurements,
            referenceAudioAnalysis ? referenceAudioAnalysis.onsets : [])
        if (!profile.valid) {
            message = profile.reason || qsTr("Reference measurements are incomplete.")
            return
        }

        var candidates = []
        for (var i = 0; i < batchResults.length; ++i) {
            var footage = batchResults[i]
            for (var j = 0; j < footage.scenes.length; ++j) {
                var scene = footage.scenes[j]
                var start = Number(scene.sourceStart)
                var end = Number(scene.sourceEnd)
                if (!isFinite(start) || !isFinite(end) || end <= start)
                    continue
                candidates.push({
                    id: footage.assetId + ":" + j,
                    assetId: footage.assetId,
                    start: start,
                    end: end,
                    duration: Number(scene.duration) || end - start,
                    motion: measuredValue(scene.motion),
                    brightness: measuredValue(scene.brightness),
                    contrast: measuredValue(scene.contrast),
                    blackRatio: measuredValue(scene.blackRatio),
                    blackFrameRatio: measuredValue(scene.blackFrameRatio),
                    labels: scene.labels || [],
                    audioInterval: candidateAudioInterval(footage.assetId, start, end),
                    audioBeats: candidateAudioBeats(footage.assetId, start, end)
                })
            }
        }

        rankedShots = Planner.rankCandidates(profile, candidates)
        editPlan = Planner.buildEditDecisionList(rankedShots, {
            targetSeconds: 20,
            minShotSeconds: 0.5,
            maxShotSeconds: 4,
            referenceShotDurations: profile.shotDurationsInOrder,
            referenceShotProfiles: profile.shotProfiles,
            referenceBeatPeriod: referenceBeatPeriod()
        })
        message = editPlan.valid
            ? qsTr("Reference-guided rough cut: %1 segments · %2 seconds. Matched using shot duration, motion, brightness, contrast, black-frame safety, optional object labels and audio onset rhythm when measurable. Inspect before editing.")
                .arg(editPlan.clips.length).arg(editPlan.actualSeconds.toFixed(1))
            : (editPlan.warning || qsTr("No usable raw-footage shots matched the reference measurements."))
    }

    function analyzeSelectedClip() {
        if (trackIndex < 0 || clipIndex < 0) {
            message = qsTr("Select a video clip first.")
            return
        }
        rankedShots = []
        editPlan = ({})
        message = qsTr("Detecting shots…")
        EditorState.scenes.detect(trackIndex, clipIndex, false)
    }

    function generatePlan() {
        if (!hasScenesForSelection || scenes.length === 0) {
            message = qsTr("Run shot analysis on this clip first.")
            return
        }

        // Scene detection supplies measured brightness, contrast and near-black ratio
        // alongside duration and motion. These are visual statistics, not semantic labels.
        var candidates = []
        var blackRejected = 0
        var assetId = EditorState.scenes.clipId
        for (var i = 0; i < scenes.length; ++i) {
            var row = scenes[i]
            var start = Number(row.sourceStart)
            var end = Number(row.sourceEnd)
            if (!isFinite(start) || !isFinite(end) || end <= start)
                continue
            var blackFrameRatio = measuredValue(row.blackFrameRatio)
            // Keep unknown measurements and naturally dark scenes; reject only clips
            // whose sampled frames are predominantly classified as full-frame black.
            if (isFinite(blackFrameRatio) && blackFrameRatio >= 0.8) {
                blackRejected += 1
                continue
            }
            var duration = Number(row.duration) || (end - start)
            candidates.push({
                id: String(i),
                assetId: assetId,
                start: start,
                end: end,
                duration: duration,
                motion: measuredValue(row.motion),
                brightness: measuredValue(row.brightness),
                contrast: measuredValue(row.contrast),
                blackRatio: measuredValue(row.blackRatio),
                blackFrameRatio: blackFrameRatio
            })
        }

        // Source-order preview only: matching this clip against itself is misleading.
        candidates.sort(function(a, b) { return a.start - b.start })
        rankedShots = candidates
        editPlan = Planner.buildEditDecisionList(rankedShots, {
            targetSeconds: 20,
            minShotSeconds: 0.5,
            maxShotSeconds: 4
        })
        message = editPlan.valid
            ? (blackRejected > 0
                ? qsTr("Preview ready: %1 segments · %2 seconds. Excluded %3 predominantly black shots; this is not an AI reference match.")
                    .arg(editPlan.clips.length).arg(editPlan.actualSeconds.toFixed(1)).arg(blackRejected)
                : qsTr("Preview ready: %1 segments · %2 seconds. This is not an AI reference match.")
                    .arg(editPlan.clips.length).arg(editPlan.actualSeconds.toFixed(1)))
            : (blackRejected > 0
                ? qsTr("No usable shots remain after excluding %1 predominantly black shots.").arg(blackRejected)
                : (editPlan.warning || qsTr("No usable shots were found.")))
    }

    Connections {
        target: EditorState.scenes
        function onAssetAudioAnalysisFinished(assetId, onsets, beats, bpm, confidence, ok, error) {
            if (root.batchAudioScanning && root.audioBatchIndex < root.batchQueue.length
                    && assetId === root.batchQueue[root.audioBatchIndex].id) {
                if (ok) {
                    root.batchAudioResults = root.batchAudioResults.concat([{
                        assetId: assetId, onsets: onsets, beats: beats, bpm: bpm, confidence: confidence
                    }])
                } else {
                    root.batchAudioFailedCount += 1
                }
                root.audioBatchIndex += 1
                root.scanNextAudioAsset()
                return
            }
            if (assetId !== root.selectedReferenceAssetId)
                return
            if (ok) {
                root.referenceAudioAnalysis = {
                    onsets: onsets, beats: beats, bpm: bpm, confidence: confidence
                }
                root.message = qsTr("Reference audio rhythm measured.")
            } else {
                root.message = error || qsTr("Reference audio analysis failed.")
            }
        }
    }

    Connections {
        target: EditorState.scenes
        function onFinished(ok, error) {
            if (root.batchCancelRequested) {
                root.batchAudioScanning = false
                root.batchScanning = false
                root.batchCancelRequested = false
                root.batchQueue = []
                root.message = qsTr("Raw-footage analysis cancelled.")
            } else if (ok && root.selectedReferenceAssetId !== "" && EditorState.scenes.referenceAssetId === root.selectedReferenceAssetId) {
                root.referenceShots = EditorState.scenes.referenceList.slice(0)
                root.message = qsTr("Reference analysed: %1 shots detected.").arg(root.referenceShots.length)
            }
            else if (ok && root.batchScanning) {
                root.batchResults = root.batchResults.concat([{
                    assetId: root.batchQueue[root.batchIndex].id,
                    name: root.batchQueue[root.batchIndex].name,
                    scenes: EditorState.scenes.referenceList.slice(0)
                }])
                root.batchIndex += 1
                root.scanNextBatchAsset()
            } else if (ok && root.hasScenesForSelection)
                root.message = qsTr("Found %1 shots. Generate a rough-cut plan next.").arg(root.scenes.length)
            else if (!ok && root.batchScanning) {
                root.batchFailedCount += 1
                root.message = qsTr("A footage scan failed; continuing with the next video.")
                root.batchIndex += 1
                root.scanNextBatchAsset()
            } else if (!ok)
                root.message = error || qsTr("Shot analysis failed.")
        }
    }

    Flickable {
        anchors.fill: parent
        contentWidth: width
        contentHeight: body.height + Theme.spacingXl * 2
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        Column {
            id: body
            x: Theme.pagePadding
            y: Theme.spacingLg
            width: parent.width - Theme.pagePadding * 2
            spacing: Theme.spacingMd

            Text {
                width: parent.width
                text: qsTr("AI Shot Planner")
                color: Theme.c.androidToolPage.foreground
                font.family: Theme.fontFamily
                font.pixelSize: Theme.fontSizeLg
                font.weight: Font.DemiBold
            }
            Text {
                width: parent.width
                wrapMode: Text.WordWrap
                text: qsTr("Analyse an imported reference video directly from the media bin, then inspect its shot structure. Timeline footage planning remains a separate step.")
                color: Theme.c.androidToolPage.foregroundMuted
                font.family: Theme.fontFamily
                font.pixelSize: Theme.fontSizeSm
            }
            Text {
                width: parent.width
                text: qsTr("REFERENCE VIDEO")
                color: Theme.c.androidToolPage.foreground
                font.family: Theme.fontFamily
                font.pixelSize: Theme.fontSizeXs
                font.weight: Font.DemiBold
            }
            ComboBox {
                id: referencePicker
                width: parent.width
                model: root.referenceAssets
                textRole: "name"
                valueRole: "id"
                enabled: !root.batchScanning && !EditorState.scenes.audioAnalyzing
                    && !EditorState.scenes.detecting
                onActivated: index => {
                    root.selectedReferenceAssetId = root.referenceAssets[index].id
                    root.referenceShots = []
                    root.referenceAudioAnalysis = null
                    root.batchAudioResults = []
                    root.batchResults = []
                    root.batchQueue = []
                    root.rankedShots = []
                    root.editPlan = ({})
                    root.message = qsTr("Reference selected. Analyse it to measure its shot structure.")
                }
            }
            Button {
                width: parent.width
                text: EditorState.scenes.detecting ? qsTr("Analyzing…") : qsTr("1 · Analyze reference video")
                enabled: !EditorState.scenes.detecting && !EditorState.scenes.audioAnalyzing
                    && !root.batchScanning && root.selectedReferenceAssetId !== ""
                onClicked: {
                    root.rankedShots = []
                    root.editPlan = ({})
                    root.message = qsTr("Analysing reference video…")
                    EditorState.scenes.detectAsset(root.selectedReferenceAssetId, 0, true)
                }
            }
            Text {
                width: parent.width
                wrapMode: Text.WordWrap
                text: root.selectedReferenceAssetId !== "" && EditorState.scenes.referenceAssetId === root.selectedReferenceAssetId
                    ? qsTr("Reference analysis: %1 detected shots").arg(EditorState.scenes.referenceList.length)
                    : qsTr("No reference analysis loaded yet.")
                color: Theme.c.androidToolPage.foregroundMuted
                font.family: Theme.fontFamily
                font.pixelSize: Theme.fontSizeSm
            }
            Button {
                width: parent.width
                text: EditorState.scenes.audioAnalyzing
                    ? qsTr("Analyzing reference audio…")
                    : qsTr("1b · Analyze reference audio rhythm")
                enabled: !EditorState.scenes.audioAnalyzing && !EditorState.scenes.detecting
                    && !root.batchScanning && root.selectedReferenceAssetId !== ""
                onClicked: {
                    root.referenceAudioAnalysis = null
                    root.message = qsTr("Analyzing reference audio for beats and onsets…")
                    EditorState.scenes.analyzeAssetAudio(root.selectedReferenceAssetId)
                }
            }
            Text {
                width: parent.width
                visible: EditorState.scenes.audioAnalyzing
                text: qsTr("Audio analysis: %1%").arg(Math.round(EditorState.scenes.audioProgress * 100))
                color: Theme.c.androidToolPage.foregroundMuted
                font.family: Theme.fontFamily
                font.pixelSize: Theme.fontSizeSm
            }
            Button {
                width: parent.width
                visible: EditorState.scenes.audioAnalyzing && !root.batchScanning
                text: qsTr("Cancel audio analysis")
                onClicked: EditorState.scenes.cancel()
            }
            Text {
                width: parent.width
                visible: root.referenceAudioAnalysis !== null
                wrapMode: Text.WordWrap
                text: root.referenceAudioAnalysis
                    ? (root.referenceAudioAnalysis.bpm > 0
                        ? qsTr("Reference audio: %1 BPM · %2 beats · %3 detected onsets · confidence %4")
                            .arg(root.referenceAudioAnalysis.bpm.toFixed(1))
                            .arg(root.referenceAudioAnalysis.beats.length)
                            .arg(root.referenceAudioAnalysis.onsets.length)
                            .arg(Math.round(root.referenceAudioAnalysis.confidence * 100))
                        : qsTr("Reference audio analysed: %1 onsets; no reliable tempo grid found.")
                            .arg(root.referenceAudioAnalysis.onsets.length))
                    : ""
                color: Theme.c.androidToolPage.foregroundMuted
                font.family: Theme.fontFamily
                font.pixelSize: Theme.fontSizeSm
            }
            Button {
                width: parent.width
                text: root.batchScanning ? qsTr("Analyzing footage and audio…") : qsTr("2 · Analyze all other footage videos and audio")
                enabled: !EditorState.scenes.detecting && !EditorState.scenes.audioAnalyzing
                    && !root.batchScanning && root.selectedReferenceAssetId !== ""
                    && root.referenceAssets.length > 1
                onClicked: root.startBatchAnalysis()
            }
            Text {
                visible: root.batchAudioScanning
                width: parent.width
                text: qsTr("Raw-footage audio progress: %1 of %2 · %3%")
                    .arg(root.audioBatchIndex + 1).arg(root.batchQueue.length)
                    .arg(Math.round(EditorState.scenes.audioProgress * 100))
                color: Theme.c.androidToolPage.foregroundMuted
                font.family: Theme.fontFamily
                font.pixelSize: Theme.fontSizeXs
            }
            Button {
                width: parent.width
                visible: root.batchScanning
                text: qsTr("Cancel full footage analysis")
                onClicked: root.cancelBatchAnalysis()
            }
            Text {
                visible: root.batchResults.length > 0 || root.batchFailedCount > 0
                width: parent.width
                wrapMode: Text.WordWrap
                text: qsTr("Raw footage analysed: %1 succeeded · %2 failed · %3 detected shots")
                    .arg(root.batchResults.length)
                    .arg(root.batchFailedCount)
                    .arg(root.batchResults.reduce(function(total, item) { return total + item.scenes.length }, 0))
                color: Theme.c.androidToolPage.foreground
                font.family: Theme.fontFamily
                font.pixelSize: Theme.fontSizeSm
            }
            Button {
                width: parent.width
                text: qsTr("3 · Match raw footage to reference")
                enabled: !root.batchScanning && root.referenceShots.length > 0 && root.batchResults.length > 0
                onClicked: root.generateReferenceMatch()
            }
            Button {
                width: parent.width
                text: qsTr("4 · Add rough cut to a new timeline track")
                enabled: !!root.editPlan.valid && root.editPlan.clips && root.editPlan.clips.length > 0
                onClicked: {
                    var result = EditorState.applyAutoEditPlan(root.editPlan.clips)
                    if (result.ok) {
                        root.message = qsTr("Added %1 trimmed clips to a new video track. Undo is available.")
                            .arg(result.clipCount)
                    } else {
                        root.message = result.error || qsTr("Could not apply the rough cut.")
                    }
                }
            }
            Button {
                width: parent.width
                text: qsTr("Analyze selected timeline clip")
                enabled: !EditorState.scenes.detecting && !EditorState.scenes.audioAnalyzing
                    && !root.batchScanning && root.trackIndex >= 0 && root.clipIndex >= 0
                onClicked: root.analyzeSelectedClip()
            }
            Button {
                width: parent.width
                text: qsTr("2 · Generate 20-second rough-cut plan")
                enabled: root.hasScenesForSelection && root.scenes.length > 0
                onClicked: root.generatePlan()
            }
            Text {
                width: parent.width
                wrapMode: Text.WordWrap
                text: root.message
                color: Theme.c.androidToolPage.foreground
                font.family: Theme.fontFamily
                font.pixelSize: Theme.fontSizeSm
            }
            Text {
                visible: EditorState.scenes.detecting
                text: qsTr("Analysis progress: %1%").arg(Math.round(EditorState.scenes.progress * 100))
                color: Theme.c.androidToolPage.foregroundMuted
                font.family: Theme.fontFamily
                font.pixelSize: Theme.fontSizeXs
            }
            Rectangle {
                width: parent.width
                height: 1
                color: Theme.c.androidToolPage.foregroundMuted
                opacity: 0.25
            }
            Text {
                visible: root.rankedShots.length > 0
                text: qsTr("Detected shots · source order")
                color: Theme.c.androidToolPage.foreground
                font.family: Theme.fontFamily
                font.pixelSize: Theme.fontSizeMd
                font.weight: Font.Medium
            }
            Repeater {
                model: root.rankedShots
                delegate: Text {
                    required property var modelData
                    width: body.width
                    wrapMode: Text.WordWrap
                    text: qsTr("Shot %1 · %2–%3s")
                        .arg(modelData.id)
                        .arg(modelData.start.toFixed(2))
                        .arg(modelData.end.toFixed(2))
                    color: Theme.c.androidToolPage.foregroundMuted
                    font.family: Theme.fontFamily
                    font.pixelSize: Theme.fontSizeSm
                }
            }
            Text {
                visible: root.editPlan.clips && root.editPlan.clips.length > 0
                text: qsTr("Edit decision list · %1 clips").arg(root.editPlan.clips.length)
                color: Theme.c.androidToolPage.foreground
                font.family: Theme.fontFamily
                font.pixelSize: Theme.fontSizeMd
                font.weight: Font.Medium
            }
            Repeater {
                model: root.editPlan.clips || []
                delegate: Column {
                    required property var modelData
                    width: body.width
                    spacing: Theme.spacingXs
                    Text {
                        width: parent.width
                        wrapMode: Text.WordWrap
                        text: qsTr("%1. Source %2 · %3–%4s · %5 · match %6/100%7%8")
                            .arg(modelData.order + 1)
                            .arg(modelData.assetId)
                            .arg(modelData.sourceIn.toFixed(2))
                            .arg(modelData.sourceOut.toFixed(2))
                            .arg(modelData.referenceDuration > 0
                                ? qsTr("reference target %1s").arg(modelData.referenceDuration.toFixed(2))
                                : qsTr("cut %1s").arg(modelData.duration.toFixed(2)))
                            .arg(Number(modelData.matchScore || 0).toFixed(1))
                            .arg(modelData.beatAligned ? qsTr(" · beat-aligned") : "")
                            .arg(modelData.referenceStyleMeasured
                                ? qsTr(" · sequence look %1").arg((modelData.referenceStyleScore * 100).toFixed(0))
                                : "")
                        color: Theme.c.androidToolPage.foregroundMuted
                        font.family: Theme.fontFamily
                        font.pixelSize: Theme.fontSizeSm
                    }
                    Text {
                        readonly property var parts: modelData.matchScoreParts || ({})
                        visible: Object.keys(parts).length > 0
                        width: parent.width
                        wrapMode: Text.WordWrap
                        text: qsTr("Score details · duration %1 · brightness %2 · contrast %3 · motion %4 · unrated quality %5 · black safety %6 · objects %7 · audio rhythm %8 · reference timing %9")
                            .arg((Number(parts.duration || 0) * 100).toFixed(0))
                            .arg((Number(parts.brightness || 0) * 100).toFixed(0))
                            .arg((Number(parts.contrast || 0) * 100).toFixed(0))
                            .arg((Number(parts.motion || 0) * 100).toFixed(0))
                            .arg((Number(parts.quality || 0) * 100).toFixed(0))
                            .arg((Number(parts.blackFrameSafety || 0) * 100).toFixed(0))
                            .arg((Number(parts.objectLabels || 0) * 100).toFixed(0))
                            .arg(parts.audioMeasured ? (Number(parts.audioRhythm || 0) * 100).toFixed(0) : qsTr("not measured"))
                            .arg(modelData.referenceDuration > 0
                                ? (Number(modelData.durationMatchScore || 0) * 100).toFixed(0)
                                : qsTr("not measured"))
                        color: Theme.c.androidToolPage.foregroundMuted
                        font.family: Theme.fontFamily
                        font.pixelSize: Theme.fontSizeXs
                    }
                }
            }
            Text {
                visible: !!root.editPlan.warning
                width: body.width
                wrapMode: Text.WordWrap
                text: root.editPlan.warning || ""
                color: Theme.c.androidToolPage.foregroundMuted
                font.family: Theme.fontFamily
                font.pixelSize: Theme.fontSizeSm
            }
            Text {
                width: body.width
                wrapMode: Text.WordWrap
                text: qsTr("Current status: matching uses measured shot duration, motion, brightness, contrast, black-frame safety and optional object labels. When both reference and candidate audio contain enough onsets, median onset spacing adds a 10% rhythm-match signal. This is not semantic style matching or automatic final export.")
                color: Theme.c.androidToolPage.foregroundMuted
                font.family: Theme.fontFamily
                font.pixelSize: Theme.fontSizeXs
            }
        }
    }
}
