import QtQuick

// Attach only to the glyphs. Every fragment uses the same sampling rectangle.
ShaderEffect {
    property Item subject
    property Item host
    property var source
    property Item backdrop: host ? host.liquidTexture : null
    property real role: 0
    property vector4d region: {
        if (!backdrop || !subject || !backdrop.width || !backdrop.height) return Qt.vector4d(0,0,0,0)
        // Subscribe to layout, animations and ListView scrolling along the path.
        for (let node = subject; node && node !== host; node = node.parent)
            void (node.x, node.y, node.scale, node.width, node.height)
        const r = subject.mapToItem(backdrop, 0, 0, subject.width, subject.height)
        return Qt.vector4d(r.x/backdrop.width, r.y/backdrop.height,
                           r.width/backdrop.width, r.height/backdrop.height)
    }
    property vector2d stepSize: Qt.vector2d(.85/Math.max(width,1), .85/Math.max(height,1))
    fragmentShader: Qt.resolvedUrl("shaders/LiquidInk.frag.qsb")
}
