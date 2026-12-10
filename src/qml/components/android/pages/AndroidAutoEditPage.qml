import QtQuick
import QtQuick.Controls.Basic
import Drift
import "../../../AutoEditPlanner.js" as Planner

// Offline shot-planning MVP. It consumes the selected clip's real scene-detection
// measurements and produces a non-destructive EDL preview; it does not insert clips.
Item {
    id: root
    property var scaffold: null
    property int trackIndex: -1
    property int clipIndex: -1
    property var rankedShots: []
    property var editPlan: ({})
    property string message: qsTr("Analyze a selected video clip to find its shots.")

    readonly property var scenes: EditorState.scenes.list
    readonly property bool hasScenesForSelection: EditorState.scenes.clipId !== ""
        && EditorState.scenes.clipId === (EditorState.clipAt(trackIndex, clipIndex)?.id || "")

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

        // Drift's detector currently provides shot duration, motion, loudness and
        // detector confidence. This MVP only scores the measured duration/motion;
        // it does not invent brightness, colour, semantic or black-frame measurements.
        var referenceRows = []
        var candidates = []
        var assetId = EditorState.scenes.clipId
        for (var i = 0; i < scenes.length; ++i) {
            var row = scenes[i]
            var start = Number(row.sourceStart)
            var end = Number(row.sourceEnd)
            if (!isFinite(start) || !isFinite(end) || end <= start)
                continue
            var duration = Number(row.duration) || (end - start)
            referenceRows.push({ duration: duration, motion: Number(row.motion) || 0 })
            candidates.push({
                id: String(i),
                assetId: assetId,
                start: start,
                end: end,
                duration: duration,
                motion: Number(row.motion) || 0
            })
        }

        var profile = Planner.createReferenceProfile(referenceRows)
        if (!profile.valid) {
            message = profile.reason
            return
        }
        rankedShots = Planner.rankCandidates(profile, candidates)
        editPlan = Planner.buildEditDecisionList(rankedShots, {
            targetSeconds: 20,
            minShotSeconds: 0.5,
            maxShotSeconds: 4
        })
        message = editPlan.valid
            ? qsTr("Plan ready: %1 shots · %2 seconds. This is a preview only.")
                .arg(editPlan.clips.length).arg(editPlan.actualSeconds.toFixed(1))
            : (editPlan.warning || qsTr("No usable shots were found."))
    }

    Connections {
        target: EditorState.scenes
        function onFinished(ok, error) {
            if (ok && root.hasScenesForSelection)
                root.message = qsTr("Found %1 shots. Generate a rough-cut plan next.").arg(root.scenes.length)
            else if (!ok)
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
                text: qsTr("Offline prototype. Uses Drift scene detection to rank shots by measured duration and motion, then previews an edit decision list.")
                color: Theme.c.androidToolPage.foregroundMuted
                font.family: Theme.fontFamily
                font.pixelSize: Theme.fontSizeSm
            }
            Button {
                width: parent.width
                text: EditorState.scenes.detecting ? qsTr("Analyzing…") : qsTr("1 · Analyze selected video")
                enabled: !EditorState.scenes.detecting && root.trackIndex >= 0 && root.clipIndex >= 0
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
                text: qsTr("Ranked shots")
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
                    text: qsTr("Shot %1 · %2–%3s · score %4")
                        .arg(modelData.id)
                        .arg(modelData.start.toFixed(2))
                        .arg(modelData.end.toFixed(2))
                        .arg(modelData.score.toFixed(1))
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
                delegate: Text {
                    required property var modelData
                    width: body.width
                    wrapMode: Text.WordWrap
                    text: qsTr("%1. Source %2 · %3–%4s")
                        .arg(modelData.order + 1)
                        .arg(modelData.assetId)
                        .arg(modelData.sourceIn.toFixed(2))
                        .arg(modelData.sourceOut.toFixed(2))
                    color: Theme.c.androidToolPage.foregroundMuted
                    font.family: Theme.fontFamily
                    font.pixelSize: Theme.fontSizeSm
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
                text: qsTr("Limitations: this first version does not compare a separate reference video, inspect colour/brightness, detect black frames, or place clips on the timeline. It only creates a reviewable plan.")
                color: Theme.c.androidToolPage.foregroundMuted
                font.family: Theme.fontFamily
                font.pixelSize: Theme.fontSizeXs
            }
        }
    }
}
