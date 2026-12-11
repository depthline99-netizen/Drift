import QtQuick
import Drift

// Phone entry point for Drift's existing point and planar motion tracking tools.
Item {
    id: root

    TrackingPanel {
        anchors.fill: parent
        shown: true
    }
}
