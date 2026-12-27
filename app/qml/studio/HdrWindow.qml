import QtQuick
Window {
    id:w
    property string _qt_sg_hdr_format:"scrgb"
    title:"HDR · scRGB"
    width:1080;height:720
    color:"black"
    Image {id:input;visible:false}
    ShaderEffect {
        anchors.centerIn:parent
        property var source:input
        property real ratio:input.sourceSize.width/Math.max(1,input.sourceSize.height)
        width:Math.min(w.width,w.height*ratio);height:width/Math.max(.01,ratio)
        fragmentShader:Qt.resolvedUrl("Hdr.frag.qsb")
    }
    Connections {
        target:Studio
        function onHdrReady(url){input.source=url;w.show();w.raise();w.requestActivate()}
    }
    Shortcut {sequence:"Esc";enabled:w.active;onActivated:w.close()}
    MouseArea {anchors.fill:parent;onDoubleClicked:w.visibility===Window.FullScreen?w.showNormal():w.showFullScreen()}
}
