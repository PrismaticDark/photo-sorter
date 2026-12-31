import QtQuick
import QtQuick.Controls
import glass

Item {
    id: overlay
    required property string kind
    required property var anchor
    signal dismissed()
    function dismiss() { motion.shown = false }
    Reveal {
        id: motion
        enter: overlay.menu ? 275 : overlay.kind === "settings" ? 440 : 365
        enterCurve: [0.24, 0.46, 0.24, 1, 1, 1]
        exit: overlay.menu ? 140 : 195
        onDismissed: overlay.dismissed()
    }
    readonly property real progress: motion.value
    readonly property bool menu: ["more", "sort", "presets", "selection", "assignCategory"].includes(kind)
    readonly property bool isPalette: kind === "palette" || kind === "replace"
    readonly property bool settings: kind === "settings"
    readonly property bool editing: kind === "edit" || kind === "filters"

    function requestClose(next) {
        if (editor.item && kind === "edit") {
            editor.item.requestClose(next)
            return
        }
        ui.leaveOverlay()
    }

    Rectangle {
        anchors.fill: parent
        color: overlay.menu || overlay.editing ? "transparent" : "#66081120"
        opacity: motion.phase(0, .94)
        MouseArea {
            anchors.fill: parent
            onClicked: if (overlay.kind !== "edit") overlay.requestClose()
        }
    }
    Item {
        id: card
        objectName: "overlayCard"
        visible: !overlay.editing
        width: Math.min(overlay.width - 44, content.item ? content.item.implicitWidth : 440)
        height: Math.min(overlay.height - 44, content.item ? content.item.implicitHeight : 300)
        x: Math.round(!overlay.menu ? (overlay.width - width) / 2
            : overlay.anchor ? Math.max(12, Math.min(overlay.width - width - 12, overlay.anchor.x + overlay.anchor.width - width))
            : overlay.width - width - 20)
        y: {
            if (!overlay.menu)
                return Math.round((overlay.height - height) * (overlay.isPalette ? 0.36 : 0.5))
            let a = overlay.anchor
            let below = a ? a.y + a.height + 6 : 80
            let above = a ? a.y - height - 6 : 0
            if (below + height > overlay.height - 12 && above >= 12)
                return Math.round(above)
            return Math.round(Math.max(12, Math.min(overlay.height - height - 12, below)))
        }
        // Grow the shell from the invoking button. Keep the loaded layout at its
        // final size throughout, so text never stretches or reflows mid-flight.
        readonly property real startX: overlay.anchor ? overlay.anchor.x + overlay.anchor.width/2 - x : width/2
        readonly property real startY: overlay.anchor ? overlay.anchor.y + overlay.anchor.height/2 - y
                                                      : overlay.menu ? 0 : height/2 + (overlay.isPalette ? -44 : 38)
        readonly property real rest: 1 - motion.value
        readonly property real unfold: motion.phase(0, .80)
        readonly property real bodyIn: motion.phase(.30, .87)
        readonly property real settle: motion.phase(.78, .92) - motion.phase(.92, 1)
        opacity: motion.phase(0, .42)
        scale: 1 + .009 * settle
        Card {
            id: shell
            objectName: "overlayShell"
            width: card.width - (card.width - Math.min(card.width, overlay.anchor ? overlay.anchor.width : 130)) * card.rest * card.rest
            height: 36 + (card.height - 36) * card.unfold
            radius: (overlay.menu ? 10 : 15) + 3 * (1 - card.unfold)
            x: (card.width - width)/2 + (card.startX - card.width/2) * card.rest * card.rest
            y: (card.height - height)/2 + (card.startY - card.height/2) * (1 - card.unfold)
            MouseArea { anchors.fill: parent }
            Ico {
                visible: overlay.settings && opacity > 0
                anchors.centerIn: parent
                icon: "settings"; width: 22; tint: ui.blue
                rotation: 110 * motion.value
                opacity: 1 - motion.phase(.23, .58)
            }
            Item {
                anchors.fill: parent
                clip: card.bodyIn < 1
                Loader {
                    id: content
                    anchors.centerIn: parent
                    width: card.width; height: card.height
                    opacity: card.bodyIn
                    scale: .954 + .046 * card.bodyIn
                    transform: Translate { y: 15 * (1 - card.bodyIn) }
                    active: !overlay.editing
                    sourceComponent: overlay.menu ? menuComponent : overlay.isPalette ? paletteComponent
                              : overlay.kind === "tags" ? tagComponent : overlay.kind === "settings" ? settingsComponent
                              : overlay.kind === "export" ? exportComponent : overlay.kind === "stackScope" ? scopeComponent : formComponent
                }
            }
        }
    }
    Loader {
        id: editor
        anchors.fill: parent
        active: overlay.editing
        source: "Editor.qml"
        opacity: motion.phase(0, .75)
    }
    Component { id: menuComponent; StudioMenu {} }
    Component { id: paletteComponent; CommandPalette {} }
    Component { id: tagComponent; TagManager {} }
    Component { id: settingsComponent; Preferences {} }
    Component {
        id: scopeComponent
        Item {
            implicitWidth: 470; implicitHeight: 148
            Txt {x:22;y:20;font.bold:true;font.pixelSize:17;text:ui.t("选择标记范围","Mark scope")}
            Txt {x:22;y:55;color:ui.muted;text:ui.t("整组操作仅包含当前筛选范围内的照片。","Only matching photos in each stack are included.")}
            Row {
                anchors.right:parent.right;anchors.rightMargin:18;y:96;spacing:8
                Btn {label:ui.t("取消","Cancel");onHit:ui.leaveOverlay()}
                Btn {objectName:"markCurrent";label:ui.t("仅当前选择","Selected only");onHit:{Studio.finishScope(false);ui.leaveOverlay()}}
                Btn {objectName:"markGroup";label:ui.t("整组照片","Whole stack");solid:true;onHit:{Studio.finishScope(true);ui.leaveOverlay()}}
            }
        }
    }
    Component { id: exportComponent; ExportPanel {} }
    Component {
        id: formComponent
        Item {
            id: form
            implicitWidth: 450
            implicitHeight: body.height + 137
            readonly property bool preset: overlay.kind === "preset"
            readonly property bool paste: overlay.kind === "paste"
            readonly property bool align: overlay.kind === "align"
            readonly property var clock: align ? Studio.alignment() : ({})
            readonly property int targetCount: (!ui.viewing && ui.st.selected) || (ui.cur.mediaId ? 1 : 0)
            readonly property bool duplicate: Object.keys(ui.o.presets).includes(nameField.text.trim())
            property var params: ["filter", "light", "curve"]
            Component.onCompleted: if (preset) nameField.forceActiveFocus()
            Txt {
                x: 21; y: 13; height: 32; width: parent.width - 82
                text: form.preset ? ui.t("保存筛选预设", "Save filter preset") : ui.l(overlay.kind)
                font.pixelSize: 17; font.bold: true
            }
            Btn {
                anchors.right: parent.right; anchors.rightMargin: 12; y: 13
                icon: "dismiss"; glyph: 14; tip: ui.t("关闭", "Close") + "  Esc"
                onHit: ui.leaveOverlay()
            }
            Column {
                id: body
                x: 21; y: 59; width: parent.width - 42; spacing: 9
                Field {
                    id: nameField
                    visible: form.preset
                    width: parent.width; height: 36
                    placeholderText: ui.t("预设名称", "Preset name")
                    onAccepted: if (submit.enabled && !form.duplicate) submit.hit()
                }
                Txt {
                    visible: form.preset && form.duplicate
                    width: parent.width; wrapMode: Text.Wrap
                    text: ui.t("预设已存在。点击「覆盖预设」替换原有筛选条件。", "This name is in use. Choose Overwrite to replace the saved filters.")
                    color: ui.muted; font.pixelSize: 12
                }
                Txt {
                    visible: form.align
                    width: parent.width; wrapMode: Text.Wrap
                    text: ui.t("参考机身   ", "Reference   ") + (form.clock.reference || "") + "\n" +
                          (form.clock.target || "") + "    " + Number(form.clock.offset || 0).toFixed(3) + " s"
                }
                Txt {
                    visible: form.align || form.paste
                    width: parent.width; wrapMode: Text.Wrap; color: ui.muted
                    text: form.align ? ui.t("校时仅影响排序和分组，原片时间保持不变。", "Only sorting and grouping use the offset. EXIF stays unchanged.")
                        : ui.t("将以下调整同步至 ", "Apply these edits to ") + form.targetCount + ui.t(" 项", " item(s)")
                }
                Grid {
                    visible: form.paste
                    columns: 2; spacing: 8
                    Repeater {
                        model: form.paste ? ["filter", "light", "curve", "crop", "angle", "rotation"] : []
                        Btn {
                            required property string modelData
                            width: (body.width - 8) / 2; height: 38
                            label: ui.l(modelData)
                            active: form.params.includes(modelData)
                            icon: active ? "checkmark" : ""
                            color: active ? ui.tint : ui.tile
                            onHit: form.params = active ? form.params.filter(t => t !== modelData) : form.params.concat(modelData)
                        }
                    }
                }
            }
            Row {
                anchors.right: parent.right; anchors.bottom: parent.bottom
                anchors.margins: 20; spacing: 8
                Btn { label: ui.t("取消", "Cancel"); onHit: ui.leaveOverlay() }
                Btn {
                    id: submit
                    solid: true
                    label: form.preset ? (form.duplicate ? ui.t("覆盖预设", "Overwrite") : ui.l("save")) : ui.t("应用", "Apply")
                    enabled: form.preset ? !!nameField.text.trim() && !!ui.nav.root :
                             form.paste ? form.params.length > 0 && form.targetCount > 0 : !!form.clock.target
                    onHit: {
                        if (form.preset) Studio.preset(nameField.text.trim(), false)
                        if (form.align) Studio.align()
                        if (form.paste) Studio.paste(form.params)
                        ui.leaveOverlay()
                    }
                }
            }
        }
    }
}
