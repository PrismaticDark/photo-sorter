import QtQuick
import QtQuick.Controls

Rectangle {
    id: strip
    readonly property int mid: ui.v.mid
    readonly property bool single: ui.v.mode === "single"
    readonly property bool tournament: ui.v.mode === "pk"
    readonly property bool burst: single && ui.cur.stack > 1
    readonly property var ids: Studio.strip
    readonly property int position: ids.indexOf(mid)
    readonly property bool compact: width < 920
    signal composeRequested(Item anchor)
    height: 74
    color: "#14171d"

    function follow() {
        if (!visible || position < 0 || film.count <= position) return
        film.positionViewAtIndex(position, ListView.Center)
        App.mediaModel.setViewportIds(ids.slice(Math.max(0, position-12), position+13))
    }
    onPositionChanged: Qt.callLater(follow)
    onVisibleChanged: Qt.callLater(follow)
    Component.onCompleted: Qt.callLater(follow)

    Rectangle { width: parent.width; height: 1; color: ui.line }
    Row {
        id: groupTitle
        anchors.left: parent.left
        anchors.leftMargin: ui.pageMargin
        anchors.verticalCenter: parent.verticalCenter
        visible: strip.burst
        spacing: 8
        Ico { icon: "stack"; tint: ui.blue; anchors.verticalCenter: parent.verticalCenter }
        Column {
            spacing: 2
            Txt {
                text: ui.cur.series === "Manual" ? ui.t("手动分组","Manual group")
                    : ui.cur.series === "Bracket" ? ui.t("包围曝光","Bracket")
                    : ui.cur.series === "Pixel Shift" ? ui.t("像素偏移","Pixel shift") : ui.l("burst")
                font.pixelSize: 12
                font.bold: true
            }
            Txt { text: (strip.position+1)+" / "+strip.ids.length; color: ui.muted; font.pixelSize: 11 }
        }
    }

    ListView {
        id: film
        objectName: "studioFilmstrip"
        readonly property real start: strip.burst ? groupTitle.x + groupTitle.width + 12 : ui.pageMargin-2
        readonly property real available: strip.width - start - (strip.burst ? actions.width+ui.pageMargin+12 : ui.pageMargin-2)
        width: Math.max(1, Math.min(available, count*78))
        height: 60
        x: Math.round(start + (available-width)/2)
        anchors.verticalCenter: parent.verticalCenter
        boundsBehavior: Flickable.StopAtBounds
        orientation: ListView.Horizontal
        clip: true
        // Do not leave asynchronous delegates pending when the darkroom closes.
        cacheBuffer: 0
        displayMarginBeginning: 156
        displayMarginEnd: 156
        model: strip.ids
        onModelChanged: Qt.callLater(strip.follow)
        onWidthChanged: Qt.callLater(strip.follow)
        WheelHandler {
            target: null
            onWheel: event => {
                const shift = event.pixelDelta.y || event.pixelDelta.x || event.angleDelta.y || event.angleDelta.x
                film.contentX = film.originX + Math.max(0, Math.min(film.contentWidth-film.width,
                                film.contentX-film.originX-shift))
                event.accepted = true
            }
        }
        delegate: Item {
            id: frame
            required property int modelData
            required property int index
            readonly property var photo: { ui.st.revision; return Studio.photo(modelData) }
            readonly property int slotIndex: strip.single ? -1 : ui.v.slots.indexOf(modelData)
            readonly property bool current: modelData === strip.mid
            readonly property bool available: strip.single || slotIndex >= 0
            readonly property bool eliminated: strip.tournament && !available && index < film.count-ui.v.remaining
            readonly property bool scored: strip.burst && ui.v.score[modelData] !== undefined
            width: 78
            height: 60
            opacity: eliminated ? 0.32 : !available ? 0.65 : 1
            Rectangle {
                anchors.fill: parent
                anchors.leftMargin: 2
                anchors.rightMargin: 2
                color: frame.current ? ui.tint : "#08090b"
                radius: 6
                border.width: frame.current ? 2 : 1
                border.color: frame.current ? ui.blue : mouse.containsMouse && frame.available
                              ? ui.ink : frame.slotIndex >= 0 ? ui.muted : ui.line
                RoundedImage {
                    anchors.fill: parent
                    anchors.margins: 3
                    radius: 3
                    Thumb { anchors.fill: parent; mid: frame.modelData; edge: 160; fillMode: Image.PreserveAspectCrop; clip: true }
                }
                Rectangle {
                    x: 4; y: 4; width: 16; height: 16; radius: 4
                    visible: frame.photo.status === "pick" || frame.photo.status === "reject"
                    color: frame.photo.status === "pick" ? "#167954" : "#ad3642"
                    Ico { anchors.centerIn: parent; width: 12; tint: "white"; icon: frame.photo.status === "pick" ? "checkmark" : "dismiss" }
                }
                Rectangle {
                    visible: !!frame.photo.stars || frame.scored
                    x: 4; y: parent.height-height-4
                    width: score.implicitWidth + 8; height: 16; radius: 4; color: "#d908090b"
                    Txt {
                        id: score
                        anchors.centerIn: parent
                        text: frame.scored ? ui.v.score[frame.modelData]+"%" : "★ "+(frame.photo.stars || 0)
                        color: frame.scored ? "white" : "#ffd36b"
                        font.pixelSize: 11
                        font.bold: true
                    }
                }
            }
            MouseArea {
                id: mouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: frame.available ? Qt.PointingHandCursor : Qt.ArrowCursor
                onClicked: {
                    if (!frame.available || frame.current) return
                    ui.playing = false
                    if (strip.single) Studio.show(frame.modelData)
                    else Studio.activate(frame.slotIndex)
                }
                ToolTip.visible: containsMouse && !pressed
                ToolTip.delay: 400
                ToolTip.text: (frame.photo.name || "") + (frame.available ? ""
                             : frame.eliminated ? ui.t(" · 已淘汰"," · Eliminated") : ui.t(" · 等待对比"," · In queue"))
            }
        }
    }

    Row {
        id: actions
        visible: strip.burst
        anchors.right: parent.right
        anchors.rightMargin: ui.pageMargin
        anchors.verticalCenter: parent.verticalCenter
        spacing: 4
        Btn {
            icon: "focus"
            label: strip.compact ? "" : ui.l("best")
            tip: ui.t("评估本组照片并查看最清晰的一张","Find the sharpest photo in this group")
            onHit: { ui.playing = false; Studio.sharpest() }
        }
        Btn {
            icon: "selectall"
            label: strip.compact ? "" : ui.t("选整组并返回","Select group")
            tip: ui.t("选中本组全部照片并返回图库","Select this group and return to the grid")+"   "+ui.o.keys.all
            onHit: ui.run("all")
        }
        Btn {
            icon: "film"
            label: strip.compact ? "" : ui.l("live")
            tip: ui.t("用本组合成实况照片","Create a motion photo from this group")
            onHit: { ui.playing = false; strip.composeRequested(this) }
        }
    }
}
