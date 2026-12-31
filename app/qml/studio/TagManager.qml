import QtQuick
import glass
import QtQuick.Controls

Item {
    id: manager
    implicitWidth: 480
    implicitHeight: Math.min(550, 300 + Math.max(2, list.count) * 40)
    readonly property int selected: ui.viewing ? 0 : ui.st.selected
    readonly property bool hasTarget: !!(selected || ui.cur.mediaId) && !App.mediaModel.loading
    readonly property bool applyNew: hasTarget && (ui.viewing || selected > 0)
    readonly property var ids: Object.keys(ui.o.tags)
    readonly property bool duplicate: ids.some(k => k !== editing && ui.o.tags[k].name.trim().toLowerCase() === nameField.text.trim().toLowerCase())
    property string editing: ""
    property string shade: ui.o.colors[0]
    function edit(id) {
        editing = id
        nameField.text = id ? ui.o.tags[id].name : ""
        shade = id ? ui.o.tags[id].color : ui.o.colors[0]
        nameField.forceActiveFocus()
        nameField.selectAll()
    }
    function apply(id) {
        let scope = selected, current = ui.cur.mediaId
        Studio.tag(id)
        // A tag can remove the current target from a filtered grid.
        if (scope !== selected || current !== ui.cur.mediaId) {
            ui.toast(ui.t("标签已更新，筛选结果已变化", "Tags updated. Filter results changed."))
            ui.leaveOverlay()
        }
    }
    function save() {
        if (!saveButton.enabled) return
        let attach = !editing && applyNew
        let id = Studio.saveTag(editing, nameField.text.trim(), shade)
        if (!id) return
        edit("")
        list.positionViewAtIndex(ids.indexOf(id), ListView.Contain)
        if (attach) apply(id)
    }
    Component.onCompleted: nameField.forceActiveFocus()
    Txt { x: 22; y: 18; text: ui.l("manage"); font.pixelSize: 17; font.bold: true }
    Btn {
        y: 12; x: parent.width - 46; icon: "dismiss"; glyph: 14; tip: ui.t("关闭", "Close") + "  Esc"
        onHit: ui.leaveOverlay()
    }
    Txt {
        x: 22; y: 50; width: parent.width - 44; color: ui.muted; font.pixelSize: 12; elide: Text.ElideMiddle
        text: !manager.hasTarget ? ui.t("可新建或编辑标签，选中照片后即可应用。", "Select photos to apply your tags.")
            : manager.selected ? ui.t("勾选后立即应用至选中的 ", "Changes apply immediately to ") + manager.selected + ui.t(" 项", " selected items")
            : ui.t("勾选后立即应用至   ", "Changes apply immediately to   ") + ui.cur.name
    }
    Rectangle { x: 22; y: 80; width: parent.width - 44; height: 1; color: ui.line }
    ListView {
        id: list
        x: 14; y: 88; width: parent.width - 28; height: parent.height - y - 209
        model: manager.ids; clip: true; boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar {}
        delegate: Rectangle {
            id: row
            required property string modelData
            readonly property var tag: ui.o.tags[modelData] || {}
            readonly property int status: { ui.st.revision; ui.v.mid; return Studio.tagState(modelData) }
            width: list.width - 10; height: 40; radius: 7
            color: manager.editing === modelData ? ui.tint : hit.containsMouse ? ui.tile : "transparent"
            Rectangle {
                x: 10; y: 11; width: 18; height: 18; radius: 5
                PressMotion { id: checkPress; down: hit.pressed; strength: .18 }
                scale: checkPress.scale
                color: row.status ? ui.solidBlue : "transparent"
                border.color: row.status ? color : ui.muted; opacity: manager.hasTarget ? 1 : 0.35
                Ico { visible: row.status === 2; anchors.centerIn: parent; icon: "checkmark"; tint: "white"; width: 13 }
                Rectangle { visible: row.status === 1; anchors.centerIn: parent; width: 10; height: 2; color: "white" }
            }
            Rectangle { x: 43; y: 14; width: 12; height: 12; radius: 6; color: row.tag.color || "transparent" }
            Txt { x: 66; width: parent.width - x - 80; height: parent.height; text: row.tag.name || "" }
            MouseArea {
                id: hit
                anchors.fill: parent; anchors.rightMargin: 76; enabled: manager.hasTarget
                hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                onClicked: manager.apply(row.modelData)
            }
            Btn {
                anchors.right: parent.right; anchors.rightMargin: 5; y: 4
                label: ui.t("编辑", "Edit"); px: 12; tone: ui.blue
                onHit: manager.edit(row.modelData)
            }
        }
        Txt {
            visible: !list.count; anchors.centerIn: parent; color: ui.muted
            text: ui.t("还没有标签，在下方创建第一个标签", "Create your first tag below")
        }
    }
    Rectangle { x: 22; y: parent.height - 200; width: parent.width - 44; height: 1; color: ui.line }
    Item {
        x: 22; y: parent.height - 188; width: parent.width - 44; height: 168
        Txt {
            height: 25; font.bold: true
            text: manager.editing ? ui.t("编辑标签", "Edit tag") : ui.t("新建标签", "New tag")
        }
        Txt {
            visible: manager.duplicate; height: 25; anchors.right: parent.right
            color: ui.dark ? "#ff938c" : "#b42330"; font.pixelSize: 12
            text: ui.t("已存在同名标签", "Name already in use")
        }
        Field {
            id: nameField
            y: 31; width: parent.width; height: 36
            placeholderText: ui.t("标签名称", "Tag name")
            onAccepted: manager.save()
        }
        Row {
            y: 79; spacing: 8
            Repeater {
                model: ui.o.colors
                Rectangle {
                    id: swatch
                    required property string modelData
                    required property int index
                    width: 31; height: 31; radius: 16; color: "transparent"
                    PressMotion { id: colorPress; down: picker.pressed; strength: .15 }
                    scale: colorPress.scale
                    border.color: manager.shade === modelData ? ui.ink : picker.containsMouse ? ui.muted : "transparent"
                    border.width: 2
                    Rectangle { anchors.centerIn: parent; color: swatch.modelData; width: 21; height: 21; radius: 11 }
                    MouseArea {
                        id: picker
                        anchors.fill: parent; cursorShape: Qt.PointingHandCursor; hoverEnabled: true
                        onClicked: manager.shade = swatch.modelData
                    }
                }
            }
        }
        Btn {
            visible: !!manager.editing; anchors.bottom: parent.bottom
            label: ui.t("删除标签…", "Delete tag…"); tone: ui.dark ? "#ff938c" : "#b42330"
            onHit: { Studio.requestDeleteTag(manager.editing); manager.edit("") }
        }
        Row {
            anchors.right: parent.right; anchors.bottom: parent.bottom; spacing: 8
            Btn {
                label: manager.editing ? ui.t("取消编辑", "Cancel") : ui.t("完成", "Done")
                onHit: if (manager.editing) manager.edit(""); else ui.leaveOverlay()
            }
            Btn {
                id: saveButton
                solid: true; enabled: !!nameField.text.trim() && !manager.duplicate
                label: manager.editing ? ui.l("save") : manager.applyNew ? ui.t("新建并应用", "Create and apply") : ui.t("新建", "Create")
                onHit: manager.save()
            }
        }
    }
}
