import QtQuick
import glass
import QtQuick.Controls

Item {
    id: palette
    implicitWidth: 630
    implicitHeight: 506
    readonly property bool replace: overlay.kind === "replace"
    function search() {
        let query = field.text.trim()
        results.model = replace ? Studio.candidates(query) : commands(query)
        results.currentIndex = results.count ? 0 : -1
        results.positionViewAtBeginning()
    }
    function execute() {
        if (results.currentIndex >= 0 && results.currentIndex < results.count)
            ui.runCommand(results.model[results.currentIndex].key)
    }
    function commands(text) {
        let q = text.toLowerCase(), matches = [], direct = []
        let icons = {
            folder: "folder", file: "image", export: "arrowupload", settings: "settings", refresh: "refresh",
            review: "checklist", undo: "arrowleft", redo: "arrowright", raw: "camera", tags: "tag",
            page: "settings", opt: "tune", stars: "star", look: "image", preset: "pin", compare: "compare",
            search: "search", edit: "crop", zoom: "zoomin", grid: "grid", film: "film", rotate: "rotate"
        }
        function add(key, name, extra) {
            let hay = (name + " " + (extra || "")).toLowerCase(), i = 0
            for (let c of q) {
                i = hay.indexOf(c, i) + 1
                if (!i) return
            }
            let row = {key: key, name: name, icon: icons[key.split(":")[0]] || (key.includes(":") ? "filter" : "arrowright")}
            if (q && (name.toLowerCase().startsWith(q) || (ui.o.keys[key] || "").toLowerCase() === q)) direct.push(row)
            else matches.push(row)
        }
        let first = ["folder", "file", "undo", "redo", "export", "refresh", "raw", "settings", "review"]
        for (let k of first.concat(Object.keys(ui.o.keys).filter(t => !first.includes(t)), ["presets"])) {
            if (k === "palette" || (k === "resume" && !ui.st.paused)) continue
            if ((!ui.o.rounds && ["first", "second"].includes(k)) || (["undo", "redo"].includes(k) && !ui.st[k])) continue
            if (!ui.cur.mediaId && ["export", "raw", "copy", "paste", "rotate", "edit", "filters", "compare"].includes(k)) continue
            add(k, ui.l(k), k + " " + (ui.o.keys[k] || ""))
        }
        for (let k of (ui.o.rounds ? ["pick", "reject", "unmarked", "new", "pending"] : ["pick", "reject", "unmarked"]))
            add("status:" + k, ui.t("筛选 · ", "Filter · ") + ui.l(k))
        for (let k of Object.keys(ui.o.tags)) add("tags:" + k, ui.t("筛选标签 · ", "Filter by tag · ") + ui.o.tags[k].name)
        for (let k of Object.keys(ui.st.facets || {}))
            for (let a of ui.st.facets[k]) add(k + ":" + a.label, ui.l(k) + " · " + a.label)
        for (let k of ui.settingsPages)
            add("page:" + k, ui.l("settings") + " · " + ui.l(k))
        function toggle(k, label) {
            add("opt:" + k, (ui.o[k] ? ui.t("关闭 · ", "Disable · ") : ui.t("开启 · ", "Enable · ")) + label)
        }
        for (let k of ["advance", "rounds", "keep", "fold", "merge", "enlarge", "hdr", "hints", "square", "flat"])
            toggle(k, k === "flat" ? ui.t("平铺子文件夹", "Include subfolders") : ui.l(k))
        for (let p of Object.keys(ui.o.presets)) add("preset:" + p, ui.l("presets") + " · " + p)
        for (let n = 0; n <= 5; n++) add("stars:" + n, ui.t("筛选 · ", "Filter · ") + n + " ★")
        toggle("gpu", ui.t("GPU 实时调色", "GPU live grading"))
        if (ui.cur.mediaId && ui.cur.kind !== "video") {
            for (let f of ui.o.looks || []) add("look:" + f, ui.t("应用滤镜 · ", "Apply look · ") + f)
            add("external:", ui.t("外部编辑副本", "Edit a copy"))
            add("peaking:", ui.t("切换峰值对焦", "Toggle focus peaking"))
        }
        add("reset:", ui.l("reset"))
        return direct.concat(matches, Studio.files(text))
    }
    Component.onCompleted: {
        search()
        field.forceActiveFocus()
    }
    Field {
        id: field
        x: 10; y: 8; height: 44; width: parent.width - 60
        leftPadding: 38; font.pixelSize: 15; search: true
        placeholderText: palette.replace ? ui.t("搜索可替换的照片…", "Find a replacement photo…")
            : ui.t("搜索命令、筛选条件、滤镜或文件名…", "Search commands, filters, looks or files…")
        background: Item {}
        Keys.onDownPressed: results.incrementCurrentIndex()
        Keys.onUpPressed: results.decrementCurrentIndex()
        onAccepted: palette.execute()
        onTextEdited: palette.search()
    }
    Btn {
        x: parent.width - 44; y: 14; icon: "dismiss"; glyph: 14
        tip: ui.t("关闭", "Close") + "  Esc"
        onHit: ui.leaveOverlay()
    }
    Rectangle { x: 1; y: 59; width: parent.width - 2; height: 1; color: ui.line }
    Txt {
        x: 22; y: 62; height: 33; color: ui.muted; font.pixelSize: 12; font.bold: true
        text: palette.replace ? ui.t("替换对比照片", "Replace comparison photo")
            : field.text.trim() ? ui.t("搜索结果", "Results") : ui.t("常用操作", "Commands")
    }
    ListView {
        id: results
        x: 10; y: 96; width: parent.width - 20; height: parent.height - y - 48; clip: true
        highlightMoveDuration: 0; keyNavigationWraps: true; boundsBehavior: Flickable.StopAtBounds
        delegate: Rectangle {
            id: result
            required property var modelData
            required property int index
            readonly property bool current: index === results.currentIndex
            width: results.width - 12; height: 39; radius: 7
            PressMotion { id: resultPress; down: resultHit.pressed; strength: .02 }
            scale: resultPress.scale
            color: current ? ui.tint : "transparent"
            Ico {
                x: 13; anchors.verticalCenter: parent.verticalCenter
                icon: result.modelData.icon; tint: result.current ? ui.blue : ui.muted; width: 16
            }
            Txt {
                x: 42; width: keycap.x - x - 10; height: parent.height
                text: result.modelData.name; color: result.current ? ui.blue : ui.ink; font.bold: result.current
                elide: Text.ElideMiddle
            }
            Rectangle {
                id: keycap
                anchors.right: parent.right; anchors.rightMargin: 10; anchors.verticalCenter: parent.verticalCenter
                width: hotkey.implicitWidth + 14; height: 23; radius: 5; visible: !!hotkey.text
                color: result.current ? ui.panel : ui.tile
                Txt {
                    id: hotkey
                    anchors.centerIn: parent; font.pixelSize: 11; color: ui.muted
                    text: ui.o.keys[result.modelData.key] || ""
                }
            }
            MouseArea {
                id: resultHit
                anchors.fill: parent; hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onPositionChanged: results.currentIndex = result.index
                onClicked: ui.runCommand(result.modelData.key)
            }
        }
        ScrollBar.vertical: ScrollBar {}
    }
    Column {
        anchors.centerIn: results; spacing: 13; visible: !results.count
        Ico { anchors.horizontalCenter: parent.horizontalCenter; icon: "search"; width: 27; tint: ui.muted }
        Txt {
            color: ui.muted
            text: palette.replace && !field.text.trim() ? ui.t("没有其他可替换的照片", "No other photos available")
                 : ui.t("没有匹配结果，请换个关键词", "No matches. Try another search.")
        }
    }
    Rectangle { x: 1; y: parent.height - 42; width: parent.width - 2; height: 1; color: ui.line }
    Txt {
        x: 22; y: parent.height - 42; height: 40; font.pixelSize: 12; color: ui.muted
        text: ui.t("↑ ↓  选择       Enter  执行       Esc  关闭", "↑ ↓  Select       Enter  Run       Esc  Close")
    }
}
