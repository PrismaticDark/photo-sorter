import QtQuick
import glass
import QtQuick.Controls
import "Words.js" as Words

Rectangle {
    id: info
    color: ui.panel
    readonly property var p: ui.cur
    readonly property var hist: Studio.histogram
    function value(key, group) {
        if (ui.o.hidden.includes(group+"."+key)) return ""
        const e = p.edits || {}
        switch (key) {
        case "folder": return p.folder || ""
        case "date": return p.shotTime ? Qt.formatDateTime(new Date(p.shotTime*1000),"yyyy-MM-dd hh:mm:ss.zzz") : ""
        case "dimensions": return p.width ? p.width+" × "+p.height : ""
        case "bytes": return p.size >= 1048576 ? (p.size/1048576).toFixed(2)+" MB"
                           : p.size ? Math.ceil(p.size/1024)+" KB" : ""
        case "duration": return p.duration ? p.duration.toFixed(1)+" s" : ""
        case "hdr": return p.hdr === "SDR" ? "" : p.hdr
        case "aspect": return p.height ? (p.width/p.height).toFixed(3) : ""
        case "angle": return e.angle ? e.angle+"°" : ""
        case "rotation": return e.rotation ? (90*e.rotation)+"°" : ""
        case "crop": return e.crop ? e.crop.map(n => Math.round(n*100)+"%").join("  ") : ""
        case "live": return p.live ? ui.t("是","Yes") : ""
        default: return p[key] === 0 ? "0" : p[key] || ""
        }
    }
    Rectangle { width: 1; height: parent.height; color: ui.line }
    Ico { x: 16; y: 15; icon: "info"; tint: ui.muted; width: 16 }
    Txt { x: 40; height: 46; font.bold: true; font.pixelSize: 14; text: ui.l("info") }
    Btn {
        anchors.right: parent.right
        anchors.rightMargin: 12
        y: 7
        icon: "tune"
        tip: ui.t("设置显示字段和顺序","Choose and reorder fields")
        onHit: ui.settings(3,this)
    }
    Rectangle { y: 45; width: parent.width; height: 1; color: ui.line }
    Flickable {
        id: scroll
        y: 46
        width: parent.width
        height: parent.height-y
        clip: true
        contentHeight: col.height+20
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar {}
        Column {
            id: col
            x: 16
            width: scroll.width-32
            Repeater {
                model: ui.o.modules
                Column {
                    id: section
                    required property string modelData
                    readonly property string group: modelData
                    readonly property var entries: (ui.o.fields[group] || []).filter(k => !!info.value(k,group))
                    readonly property bool histogram: group === "hist"
                    readonly property bool tags: group === "tags"
                    property bool expanded: true
                    visible: !ui.o.hidden.includes(group) && (histogram || tags || entries.length > 0)
                    width: col.width
                    Item {
                        width: parent.width
                        height: 40
                        Ico {
                            width: 13; y: 14
                            icon: "chevronright"
                            rotation: section.expanded ? 90 : 0
                            Behavior on rotation { NumberAnimation { duration: 240; easing.type: Easing.OutBack } }
                            tint: fold.containsMouse ? ui.blue : ui.muted
                        }
                        Txt {
                            x: 21
                            height: parent.height
                            font.bold: true
                            text: section.histogram ? ui.t("RGB 直方图","RGB histogram") : Words.moduleName(section.group,ui.o.english)
                            color: fold.containsMouse ? ui.blue : ui.ink
                        }
                        MouseArea {
                            id: fold
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: section.expanded = !section.expanded
                        }
                        Btn {
                            visible: section.tags
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            label: ui.l("manage")
                            tone: ui.blue
                            px: 12; height: 28
                            onHit: ui.pop("tags",this)
                        }
                    }
                    Column {
                        visible: section.histogram && section.expanded
                        width: parent.width
                        spacing: 5
                        Rectangle {
                            width: parent.width; height: 102; radius: 6
                            color: "#0a0c10"; border.color: ui.line
                            Repeater {
                                model: 3
                                Rectangle { required property int index; x: Math.round(parent.width*(index+1)/4); width: 1; y: 1; height: parent.height-2; color: "#282c33" }
                            }
                            Canvas {
                                id: plot
                                anchors.fill: parent
                                anchors.margins: 4
                                property var bins: section.histogram ? info.hist.bins || [] : []
                                onBinsChanged: requestPaint()
                                onVisibleChanged: if (visible) requestPaint()
                                onPaint: {
                                    const c = getContext("2d")
                                    c.reset()
                                    if (!bins.length) return
                                    c.globalCompositeOperation = "lighter"
                                    for (let k=0; k<3; k++) {
                                        c.fillStyle = ["#c93732","#27b957","#207dec"][k]
                                        c.beginPath()
                                        c.moveTo(0,height)
                                        for (let i=0; i<256; i++) c.lineTo(i*width/255,height*(1-bins[k][i]))
                                        c.lineTo(width,height)
                                        c.closePath()
                                        c.fill()
                                    }
                                }
                            }
                            Txt {
                                visible: !plot.bins.length
                                anchors.centerIn: parent
                                color: ui.muted; font.pixelSize: 12
                                text: ui.t("暂无直方图","No histogram")
                            }
                        }
                        Item {
                            visible: !ui.o.hidden.includes("hist.clipping") && plot.bins.length > 0
                            width: parent.width; height: 18
                            Repeater {
                                model: 2
                                Row {
                                    required property int index
                                    readonly property bool clipped: !!(index ? info.hist.high : info.hist.low)
                                    x: index ? parent.width-width : 0
                                    spacing: 5
                                    Rectangle { anchors.verticalCenter: parent.verticalCenter; width: 7; height: 7; radius: 4; color: parent.clipped ? "#ffcf60" : ui.muted }
                                    Txt {
                                        height: 18; font.pixelSize: 11
                                        text: index
                                            ? (parent.clipped ? ui.t("高光溢出","Clipped highlights") : ui.t("高光","Highlights"))
                                            : (parent.clipped ? ui.t("暗部溢出","Clipped shadows") : ui.t("暗部","Shadows"))
                                        color: parent.clipped ? "#ffcf60" : ui.muted
                                    }
                                }
                            }
                        }
                    }
                    Flow {
                        visible: section.tags && section.expanded
                        width: parent.width
                        spacing: 5
                        Txt { visible: !(info.p.tags || []).length; height: 20; text: ui.t("暂无标签","No tags"); color: ui.muted; font.pixelSize: 12 }
                        Repeater {
                            model: section.tags ? info.p.tags || [] : []
                            Rectangle {
                                id: tagChip
                                required property string modelData
                                readonly property var tag: ui.o.tags[modelData] || {}
                                PressMotion { id: tagPress; down: remove.pressed; strength: .055 }
                                scale: tagPress.scale
                                color: remove.containsMouse ? ui.hover : ui.tile
                                width: Math.min(section.width,tagName.implicitWidth+49)
                                height: 27; radius: 6
                                Rectangle { x: 9; y: 10; width: 8; height: 8; radius: 4; color: tagChip.tag.color || ui.ink }
                                Txt { id: tagName; x: 23; height: parent.height; width: parent.width-48; text: tagChip.tag.name || ""; font.pixelSize: 12 }
                                Ico { anchors.right: parent.right; anchors.rightMargin: 8; anchors.verticalCenter: parent.verticalCenter; width: 11; icon: "dismiss"; tint: ui.muted }
                                MouseArea {
                                    id: remove
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    hoverEnabled: true
                                    ToolTip.visible: containsMouse
                                    ToolTip.delay: 400
                                    ToolTip.text: ui.t("移除标签 ","Remove tag ")+(tagChip.tag.name || "")
                                    objectName: "removePhotoTag"
                                    onClicked: Studio.removePhotoTag(ui.v.mid, tagChip.modelData)
                                }
                            }
                        }
                    }
                    Column {
                        id: rows
                        width: parent.width
                        spacing: 6
                        visible: !section.histogram && !section.tags && section.expanded
                        Repeater {
                            model: section.entries
                            Item {
                                required property string modelData
                                width: rows.width
                                height: Math.max(20,val.implicitHeight,key.implicitHeight)
                                Txt {
                                    id: key
                                    width: ui.o.english ? 96 : 74
                                    text: modelData === "folder" ? ui.t("位置","Location") : ui.l(modelData)
                                    color: ui.muted
                                    font.pixelSize: 12
                                    wrapMode: Text.Wrap
                                    elide: Text.ElideNone
                                }
                                Txt {
                                    id: val
                                    x: key.width+8
                                    width: parent.width-x
                                    text: info.value(modelData,section.group) || ""
                                    font.pixelSize: 12
                                    wrapMode: Text.Wrap
                                    elide: Text.ElideNone
                                }
                            }
                        }
                    }
                    Item { width: 1; height: 12; visible: section.expanded }
                    Rectangle { width: parent.width; height: 1; color: ui.line }
                }
            }
        }
        Txt {
            visible: col.height === 0
            x: 16; y: 20; width: parent.width-32
            text: ui.t("没有可显示的字段，可在上方设置中选择。","No fields to show. Choose fields in the settings above.")
            color: ui.muted; wrapMode: Text.Wrap; elide: Text.ElideNone
        }
    }
}
