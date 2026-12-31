import QtQuick

// Complete the downstroke even for a tap shorter than one frame.
QtObject {
    id: motion
    property bool down: false
    property real depth: 0
    property real strength: 0.075
    readonly property real scale: 1 - strength * depth
    function pulse() {
        release.stop()
        press.restart()
    }
    onDownChanged: {
        if (down) pulse()
        else if (!press.running) release.restart()
    }
    property NumberAnimation press: NumberAnimation {
        target: motion; property: "depth"; to: 1
        duration: 72; easing.type: Easing.OutCubic
        onFinished: if (!motion.down) motion.release.restart()
    }
    property NumberAnimation release: NumberAnimation {
        target: motion; property: "depth"; to: 0
        duration: 310; easing.type: Easing.OutBack; easing.overshoot: 2.25
    }
}
