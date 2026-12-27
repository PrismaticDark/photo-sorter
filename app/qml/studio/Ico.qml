import QtQuick
import QtQuick.Controls
Image {
    property string icon
    property color tint: ui.ink
    width: 17
    height: width
    source: icon ? "image://icon/"+icon+"/"+String(tint).slice(1) : ""
    sourceSize: Qt.size(width*2,height*2)
}
