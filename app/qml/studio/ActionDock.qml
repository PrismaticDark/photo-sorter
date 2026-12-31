import QtQuick
import glass

// The glass opens first. Keep the rows at their final layout width so the
// narrow/two-row breakpoints don't change while the capsule expands.
LiquidCapsule {
    id: dock
    required property real reveal
    readonly property real extent: 1 - Math.pow(1 - reveal, 2.5)
    readonly property real inkIn: Math.max(0, Math.min(1, (reveal - .55) / .36))
    readonly property real bounce: .014 * Math.sin(Math.PI * Math.max(0, (reveal - .75) * 4))
    opacity: Math.min(1, reveal * 3)
    transform: [
        Scale {
            origin.x: dock.width / 2; origin.y: dock.height / 2
            xScale: (1 - dock.extent) * dock.height / Math.max(1, dock.width) + dock.extent + dock.bounce
            yScale: .84 + .16 * dock.reveal + dock.bounce
        },
        Translate { y: 16 * (1 - dock.reveal) }
    ]
}
