import QtQuick
import glass
import QtQuick.Controls
Row {
    property color emptyTone: ui.dark ? "#d2d8e4" : "#506079"
    property int rating: 0
    property bool multiple: false
    property int size: 27
    Repeater {
        model: 5
        Btn {
            capsule: Tokens.liquidHost(this)
            gold: parent.rating > index
            required property int index
            width: parent.size; height: width
            label: parent.rating>index ? "★" : "☆"
            px: 19
            tip: (index+1)+" ★   ·   "+ui.o.keys["star"+(index+1)]
            tone: parent.rating>index ? (ui.dark ? "#ffce59" : "#9e5900") : parent.emptyTone
            onHit: Studio.rate("stars",!parent.multiple && parent.rating===index+1 ? 0 : index+1)
        }
    }
}
