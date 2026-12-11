import QtQuick
import Drift

// Phone entry point for Drift's existing keyframe lanes and curve editor.
Item {
    id: root

    KeyframesPanel {
        anchors.fill: parent
        shown: true
    }
}
