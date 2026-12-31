import QtQuick
import glass
import QtQuick.Controls

Item {
    id: menu
    implicitWidth: isMore ? 316 : 280
    implicitHeight: Math.min(overlay.height - 50, list.count * list.rowHeight + footer.height + 56)
    readonly property string kind: overlay.kind
    readonly property bool isMore: kind === "more"
    readonly property bool presets: kind === "presets"
    readonly property bool sorting: kind === "sort"
    readonly property var icons: ({
        folder: "folder", file: "image", review: "checklist", first: "play", second: "pending",
        undo: "arrowleft", redo: "arrowright", resume: "compare", raw: "camera", align: "clock",
        presets: "pin", refresh: "refresh", settings: "settings"
    })
    readonly property var entries: {
        if (kind==="assignCategory") return settingsBridge.categoryList.map(c=>c.name)
        if (isMore) {
            let items = ["folder", "file", "review", "undo", "redo"]
            if (ui.o.rounds) items.push("first", "second")
            if (ui.st.paused) items.push("resume")
            return items.concat("categories","raw", "align", "presets", "refresh", "settings")
        }
        if (presets) return Object.keys(ui.o.presets)
        if (sorting) return ui.t(["文件名 ↑", "文件名 ↓", "拍摄时间 ↑ · 从早到晚", "星级 ↓ · 从高到低", "文件大小 ↓ · 从大到小",
                                 "拍摄时间 ↓ · 从晚到早", "星级 ↑ · 从低到高", "文件大小 ↑ · 从小到大"],
                                ["Name ↑", "Name ↓", "Time ↑ · Oldest first", "Stars ↓ · Highest first", "Size ↓ · Largest first",
                                 "Time ↓ · Newest first", "Stars ↑ · Lowest first", "Size ↑ · Smallest first"])
        return ui.o.rounds ? ["total", "pick", "reject", "unmarked", "new", "pending"] : ["total", "pick", "reject", "unmarked"]
    }
    property string removing: ""
    function available(key) {
        if (!isMore) return !!ui.nav.root
        if (key === "undo" || key === "redo") return !!ui.st[key]
        if (["raw", "align", "first", "second"].includes(key)) return ui.st.visible > 0
        if (key === "refresh") return !!ui.nav.root
        return true
    }
    function choose(i) {
        if (i < 0 || i >= entries.length || !available(entries[i])) return
        if(kind==="assignCategory"){const id=settingsBridge.categoryList[i].id;ui.leaveOverlay();Studio.category(id);return}
        let key = entries[i]
        if (isMore) { ui.run(key); return }
        if (presets || !sorting) Studio.leave()
        if (sorting) Studio.filter("sort", i)
        else if (presets) Studio.filter("preset", key)
        else if ((ui.st.filters.status || "total") !== key) Studio.filter("status", key === "total" ? "" : key)
        ui.leaveOverlay()
    }
    function reset() {
        removing = ""
        list.currentIndex = sorting ? ui.st.sort : kind === "selection" ? entries.indexOf(ui.st.filters.status || "total") : -1
        list.positionViewAtBeginning()
        menu.forceActiveFocus()
    }
    Component.onCompleted: reset()
    onKindChanged: Qt.callLater(reset)
    Keys.onDownPressed: list.incrementCurrentIndex()
    Keys.onUpPressed: list.decrementCurrentIndex()
    Keys.onReturnPressed: choose(list.currentIndex)
    Keys.onEnterPressed: choose(list.currentIndex)
    Txt {
        x: 17; y: 4; height: 36; font.pixelSize: 12; font.bold: true; color: ui.muted
        text: menu.isMore ? ui.t("更多操作", "More actions") : menu.kind === "selection" ? ui.t("按状态筛选", "Filter by status") : ui.l(menu.kind)
    }
    Btn {
        y: 5; anchors.right: parent.right; anchors.rightMargin: 8
        icon: "dismiss"; glyph: 13; tip: ui.t("关闭", "Close") + "  Esc"
        onHit: ui.leaveOverlay()
    }
    ListView {
        id: list
        x: 7; y: 42; width: parent.width - 14; height: parent.height - y - footer.height - 11
        readonly property int rowHeight: 35
        clip: true; boundsBehavior: Flickable.StopAtBounds
        model: menu.entries
        highlightMoveDuration: 0
        keyNavigationWraps: true
        delegate: Rectangle {
            id: entry
            required property string modelData
            required property int index
            readonly property bool selected: menu.sorting ? ui.st.sort === index
                : menu.kind === "selection" && (ui.st.filters.status || "total") === modelData
            readonly property bool confirming: menu.presets && menu.removing === modelData
            readonly property bool allowed: menu.available(modelData)
            width: list.width - (list.contentHeight > list.height ? 9 : 0); height: list.rowHeight
            PressMotion { id: entryPress; down: hover.pressed; strength: .03 }
            scale: entryPress.scale
            radius: 7; color: selected ? ui.tint : hover.containsMouse || ListView.isCurrentItem ? ui.tile : "transparent"
            Ico {
                x: 10; anchors.verticalCenter: parent.verticalCenter; width: 16
                icon: menu.isMore ? menu.icons[entry.modelData] || "" : entry.selected ? "checkmark" : menu.presets ? "pin" : ""
                tint: entry.selected ? ui.blue : ui.muted; opacity: entry.allowed ? 1 : 0.45
            }
            Txt {
                x: 36; height: parent.height; width: shortcut.x - x - 8
                text: (menu.presets || menu.sorting || menu.kind==="assignCategory") ? entry.modelData : ui.l(entry.modelData)
                color: entry.selected ? ui.blue : ui.ink; font.bold: entry.selected
                opacity: entry.allowed ? 1 : 0.45
            }
            Txt {
                id: shortcut
                anchors.right: parent.right; anchors.rightMargin: menu.presets ? remove.width + 2 : 12
                height: parent.height; color: ui.muted; font.pixelSize: 11
                text: menu.isMore ? ui.o.keys[entry.modelData] || "" : menu.kind === "selection" ? (ui.st.stats[entry.modelData] || 0) : ""
                opacity: entry.allowed ? 1 : 0.45
            }
            MouseArea {
                id: hover
                anchors.fill: parent
                hoverEnabled: true; enabled: entry.allowed
                cursorShape: Qt.PointingHandCursor
                onClicked: menu.choose(entry.index)
            }
            Btn {
                id: remove
                visible: menu.presets
                anchors.right: parent.right; anchors.verticalCenter: parent.verticalCenter
                icon: entry.confirming ? "" : "delete"; glyph: 14
                label: entry.confirming ? ui.t("确认删除", "Delete?") : ""
                tip: ui.t("删除预设", "Delete preset")
                tone: entry.confirming ? (ui.dark ? "#ff8e86" : "#be3232") : ui.muted
                onHit: {
                    if (entry.confirming) {
                        menu.removing = ""
                        Studio.preset(entry.modelData, true)
                    } else menu.removing = entry.modelData
                }
            }
        }
        ScrollBar.vertical: ScrollBar {}
    }
    Column {
        id: footer
        visible: menu.presets
        anchors.bottom: parent.bottom; anchors.bottomMargin: 10; x: 10
        height: visible ? implicitHeight : 0; width: parent.width - 20; spacing: 8
        Txt {
            visible: !list.count; x: 9; height: 26; color: ui.muted
            text: ui.t("还没有筛选预设", "No saved filters yet")
        }
        Btn {
            icon: "add"; glyph: 15; width: parent.width; active: true
            label: ui.t("保存当前筛选条件", "Save current filters")
            enabled: !!ui.nav.root
            onHit: ui.pop("preset")
        }
    }
}
