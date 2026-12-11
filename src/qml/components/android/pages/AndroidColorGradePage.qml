import QtQuick
import Drift

// Phone entry point for Drift's full colour grading panel.
Item {
    id: root

    ColorPanel {
        anchors.fill: parent
        shown: true
    }
}
