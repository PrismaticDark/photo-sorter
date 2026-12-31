import QtQuick
import glass
import QtQuick.Controls

Item {
    id: panel
    implicitWidth: 550
    implicitHeight: plan.count ? 548 : 210
    readonly property var plan: {
        ui.st.revision
        ui.o.tagDirs
        ui.v.mid
        return Studio.exportPlan()
    }
    property bool bake: false
    readonly property int outputs: bake ? plan.bakeCount : plan.copyCount
    Txt {
        x: 22; y: 17; font.pixelSize: 18; font.bold: true
        text: ui.l("export")
    }
    Btn {
        x: parent.width - 47; y: 13; icon: "dismiss"; glyph: 14; tip: ui.t("关闭", "Close") + "  Esc"
        onHit: ui.leaveOverlay()
    }
    Txt {
        visible: !panel.plan.count
        x: 22; y: 77; width: parent.width - 44; wrapMode: Text.Wrap; color: ui.muted
        text: ui.t("当前没有可导出的照片，请在图库中选择文件。", "Select files in the library before exporting.")
    }
    Item {
        visible: panel.plan.count > 0
        x: 22; y: 54; width: parent.width - 44; height: parent.height - y - 73
        Txt {
            height: 24; font.bold: true
            text: panel.plan.selected ? ui.t("已选 ", "Selected · ") + panel.plan.count + ui.t(" 项", " items")
                : ui.t("仅导出当前文件", "Current file only")
        }
        Txt {
            height: 24; anchors.right: parent.right; color: ui.muted; font.pixelSize: 12
            text: panel.plan.stacks > 0 ? ui.t("仅处理列表中的堆叠成员", "Only listed stack members are included") : ""
        }
        Rectangle {
            y: 31; width: parent.width; height: 127; color: ui.tile; radius: 8
            ListView {
                id: entries
                x: 8; y: 5; width: parent.width - 16; height: parent.height - 10
                clip: true; model: panel.plan.entries; boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar {}
                delegate: Item {
                    id: entry
                    required property var modelData
                    width: entries.width - 12; height: 38
                    Ico {
                        x: 6; width: 16; anchors.verticalCenter: parent.verticalCenter; tint: ui.muted
                        icon: entry.modelData.kind === "video" ? "film" : entry.modelData.stack > 1 ? "stack" : "image"
                    }
                    Txt {
                        x: 33; width: detail.x - x - 10; height: parent.height; elide: Text.ElideMiddle
                        text: entry.modelData.name
                    }
                    Txt {
                        id: detail
                        anchors.right: parent.right; height: parent.height; font.pixelSize: 12; color: ui.muted
                        width: Math.min(implicitWidth, parent.width * 0.46); elide: Text.ElideMiddle
                        text: entry.modelData.kind === "video" ? ui.t("视频 · 复制原件", "Video · Copy")
                            : !panel.bake && entry.modelData.pair ? "+ " + entry.modelData.pair
                            : entry.modelData.stack > 1 ? ui.t("堆叠成员", "Stack member") : ""
                    }
                    MouseArea {
                        id: hover
                        anchors.fill: parent; hoverEnabled: true; acceptedButtons: Qt.NoButton
                        ToolTip.visible: containsMouse; ToolTip.delay: 650
                        ToolTip.text: entry.modelData.name + (!panel.bake && entry.modelData.pair ? " + " + entry.modelData.pair : "")
                    }
                }
            }
        }
        Row {
            y: 175; width: parent.width; spacing: 10
            Repeater {
                model: 2
                Rectangle {
                    id: format
                    required property int index
                    readonly property bool active: panel.bake === (index === 1)
                    width: (parent.width - 10) / 2; height: 79; radius: 9
                    PressMotion { id: formatPress; down: pick.pressed; strength: .032 }
                    scale: formatPress.scale
                    color: active ? ui.tint : pick.containsMouse ? ui.hover : ui.panel
                    border.color: active ? ui.blue : ui.line
                    Rectangle {
                        x: 13; y: 15; width: 15; height: 15; radius: 8
                        color: "transparent"; border.color: format.active ? ui.blue : ui.muted
                        Rectangle { visible: format.active; anchors.centerIn: parent; width: 9; height: 9; radius: 5; color: ui.blue }
                    }
                    Txt {
                        x: 37; y: 12; font.bold: true; color: format.active ? ui.blue : ui.ink
                        text: format.index ? ui.t("导出 JPEG", "Render JPEG") : ui.t("复制原件", "Copy originals")
                    }
                    Txt {
                        x: 13; y: 39; width: parent.width - 26; font.pixelSize: 12; color: ui.muted; wrapMode: Text.Wrap
                        text: format.index ? ui.t("应用调整，视频保留原格式", "Apply edits. Videos stay unchanged.")
                                           : ui.t("包含配对的 RAW 和 JPG", "Include both RAW and JPEG pairs")
                    }
                    MouseArea {
                        id: pick
                        anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                        onClicked: panel.bake = format.index === 1
                    }
                }
            }
        }
        Btn {
            y: 268; height: 32; icon: ui.o.tagDirs ? "checkmark" : "folder"
            glyph: 15; label: ui.l("tagDirs"); active: ui.o.tagDirs
            color: active ? ui.tint : ui.tile
            onHit: ui.toggle("tagDirs")
        }
        Txt {
            y: 312; width: parent.width; wrapMode: Text.Wrap; color: ui.muted; font.pixelSize: 12
            text: (ui.o.tagDirs ? ui.t("多标签文件会在每个标签文件夹各导出一份。", "Files with multiple tags are exported once per tag. ") : "")
                + ui.t("同名文件自动追加 -1、-2 等后缀，保留已有文件。", "Existing files are kept and new copies get a numbered suffix.")
        }
        Rectangle { width: parent.width; height: 1; y: parent.height; color: ui.line }
    }
    Txt {
        visible: panel.plan.count > 0
        x: 22; y: parent.height - 54; height: 35; font.bold: true
        text: ui.t("预计导出 ", "Output · ") + panel.outputs + ui.t(" 个文件", " files")
    }
    Row {
        anchors.right: parent.right; anchors.bottom: parent.bottom
        anchors.margins: 20; spacing: 9
        Btn { label: ui.t("取消", "Cancel"); onHit: ui.leaveOverlay() }
        Btn {
            visible: panel.plan.count > 0; enabled: panel.outputs > 0
            icon: "arrowupload"; label: ui.t("选择位置并导出…", "Export to…"); solid: true
            onHit: if (Studio.exportFiles(panel.bake)) ui.leaveOverlay()
        }
    }
}
