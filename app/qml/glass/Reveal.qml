import QtQuick

// One clock per transition. A reversal starts from the current position.
QtObject {
    id: motion
    property bool shown: true
    property int enter: 360
    property int exit: 175
    property var enterCurve: [0.18, 0.72, 0.22, 1, 1, 1]
    property real value: 0
    property bool ready: false
    signal dismissed()

    // Stagger children on the same timeline without starting separate timers.
    function phase(start, end) {
        const t = Math.max(0, Math.min(1, (value - start) / (end - start)))
        return t * t * (3 - 2 * t)
    }
    function replay() {
        travel.stop()
        value = 0
        if (shown) move()
    }
    function move() {
        travel.stop()
        travel.to = shown ? 1 : 0
        travel.duration = Math.max(1, Math.round((shown ? enter : exit) * Math.abs(travel.to - value)))
        travel.easing.bezierCurve = shown ? enterCurve : [0.42, 0, 0.75, 0.38, 1, 1]
        travel.start()
    }
    property NumberAnimation travel: NumberAnimation {
        target: motion
        property: "value"
        easing.type: Easing.BezierSpline
        onFinished: if (!motion.shown) motion.dismissed()
    }
    onShownChanged: if (ready) move()
    Component.onCompleted: {
        ready = true
        if (shown) move()
    }
}
