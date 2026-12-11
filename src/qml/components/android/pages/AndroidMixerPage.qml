import QtQuick
import Drift

// Phone entry point for Drift's existing multi-track mixer panel.
Item {
    id: root

    AudioMixerPanel {
        anchors.fill: parent
    }
}
