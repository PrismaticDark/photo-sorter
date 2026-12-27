import QtQuick
import QtQuick.Controls
Image {
    id: pic
    property int mid
    property int edge: 384
    function ask() { source = mid>0 ? App.mediaModel.thumbUrlById(mid,edge) : "" }
    onMidChanged: ask()
    Component.onCompleted: ask()
    asynchronous: true
    cache: false
    fillMode: Image.PreserveAspectFit
    Connections {
        target: App.mediaModel
        function onThumbUrlChanged(id) { if (id===pic.mid) pic.source = App.mediaModel.thumbUrl(id) }
    }
}
