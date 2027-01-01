"""Render the expanding dock at 150% DPI with D3D11 WARP, without a desktop."""
import os
import sys
from pathlib import Path

os.environ.update(QT_QPA_PLATFORM="offscreen", QT_QUICK_BACKEND="rhi")

from PySide6.QtCore import QObject, QRectF, QSize, QUrl
from PySide6.QtGui import (QGuiApplication, QImage, QRhiColorAttachment,
                           QRhiReadbackDescription, QRhiReadbackResult,
                           QRhiRenderBuffer, QRhiTexture, QRhiTextureRenderTargetDescription)
from PySide6.QtQuick import (QQuickRenderControl, QQuickRenderTarget, QQuickWindow,
                             QSGRendererInterface)
from PySide6.QtQml import QQmlComponent, QQmlEngine

QML = Path(__file__).resolve().parents[1] / "app/qml"

# The dock can first become visible midway through its entry when scanning
# finishes. Its actual x/y/width/height do not change during this animation.
SCENE = b"""
import QtQuick
import glass
Item {
    id: scene
    width: 1280; height: 150
    property real progress: .2
    property int shift: 0
    property bool night: false
    onNightChanged: Tokens.appearanceMode = night ? "dark" : "light"
    Rectangle {
        id: grid
        x: 16; width: 1248; height: 150; color: "white"
        transform: Translate { y: 24 * (1 - scene.progress) }
        Repeater {
            model: 6
            Rectangle {
                required property int index
                x: index * 208 + 10; width: 188; height: 150
                color: (index + scene.shift) % 2 ? "#174992" : "#bb3030"
            }
        }
    }
    ActionDock {
        objectName: "dock"
        x: 20; y: 48; width: 1240; height: 56
        reveal: scene.progress; backdrop: grid
    }
}
"""


def main():
    if sys.platform != "win32":
        print("SKIP D3D11 requires Windows")
        return
    app = QGuiApplication([])
    QQuickWindow.setSceneGraphBackend("rhi")
    QQuickWindow.setGraphicsApi(QSGRendererInterface.Direct3D11)
    render = QQuickRenderControl()
    window = QQuickWindow(render)
    config = window.graphicsConfiguration()
    config.setPreferSoftwareDevice(True)
    window.setGraphicsConfiguration(config)
    assert render.initialize()
    rhi = render.rhi()
    size = QSize(1920, 225)
    texture = rhi.newTexture(QRhiTexture.RGBA8, size, 1,
                             QRhiTexture.RenderTarget | QRhiTexture.UsedAsTransferSource)
    depth = rhi.newRenderBuffer(QRhiRenderBuffer.DepthStencil, size)
    assert texture.create() and depth.create()
    target = rhi.newTextureRenderTarget(QRhiTextureRenderTargetDescription(
        QRhiColorAttachment(texture), depth))
    render_pass = target.newCompatibleRenderPassDescriptor()
    target.setRenderPassDescriptor(render_pass)
    assert target.create()
    output = QQuickRenderTarget.fromRhiRenderTarget(target)
    output.setDevicePixelRatio(1.5)
    window.setRenderTarget(output)
    window.resize(1280, 150)
    engine = QQmlEngine()
    engine.addImportPath(str(QML))
    component = QQmlComponent(engine)
    component.setData(SCENE, QUrl.fromLocalFile(str(QML / "studio/DockProbe.qml")))
    assert component.isReady(), component.errorString()
    scene = component.create()
    scene.setParentItem(window.contentItem())
    dock = scene.findChild(QObject, "dock")
    capture = next(c for c in dock.childItems() if c.inherits("QQuickShaderEffectSource"))

    def frame():
        app.processEvents()
        render.polishItems()
        render.beginFrame()
        render.sync()
        render.render()
        pixels = QRhiReadbackResult()
        batch = rhi.nextResourceUpdateBatch()
        batch.readBackTexture(QRhiReadbackDescription(texture), pixels)
        render.commandBuffer().resourceUpdate(batch)
        render.endFrame()
        rhi.finish()
        return QImage(bytes(pixels.data), size.width(), size.height(), QImage.Format_RGBA8888).copy()

    try:
        for progress in (.2, .4, .7, .9, 1):
            scene.setProperty("progress", progress)
            frame()
            expected = dock.mapRectToItem(capture.property("sourceItem"),
                                          QRectF(0, 0, dock.width(), dock.height()))
            assert capture.property("sourceRect") == expected, progress
        for shift in range(4):
            night = shift >= 2
            scene.setProperty("night", night)
            scene.setProperty("shift", shift)
            image = frame()
            for i in range(6):
                # Check both sides of each gap as well as each column's center.
                center = 180 + i * 312
                for x in (center - 128, center, center + 128):
                    color = image.pixelColor(x, 114)
                    sign = 1 if (i+shift) % 2 == 0 else -1
                    assert sign * (color.red() - color.blue()) > 12, (shift, x, color)
                # Equal-color tiles should have the same tint at the ends and center.
                assert image.pixelColor(center, 114) == image.pixelColor(180 + (2+i%2)*312, 114)
        print("PASS D3D11 dock animation, six aligned columns and uniform glass tint")
    finally:
        scene.setParentItem(None)
        render.invalidate()
        for resource in (target, render_pass, depth, texture):
            resource.destroy()


if __name__ == "__main__":
    main()
