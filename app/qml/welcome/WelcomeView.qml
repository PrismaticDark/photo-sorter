import QtQuick
import glass

/*
 * WelcomeView —— 启动时的工作目录选择页。
 *
 * 流程：启动 → 本页 → 选择工作目录（原生对话框 / 最近目录）→ 进入工作区。
 * 双轨主题；路径用等宽字体，强调「工作目录」而不是某个固定首页。
 */
Item {
    id: root

    signal accepted()

    readonly property var bridge: appBridge
    readonly property bool hasWorkspace: bridge ? bridge.workspacePath !== "" : false

    // 最近使用：最多保留 12 条（后端同样限制），列表里最多露出 5 行，其余上下滑动
    readonly property var recentList: (bridge && bridge.recentDirs) ? bridge.recentDirs : []
    readonly property int recentCount: recentList ? recentList.length : 0
    readonly property int recentVisibleRows: 5
    readonly property int recentRowHeight: 36
    readonly property int recentRowGap: 4
    readonly property int recentPitch: recentRowHeight + recentRowGap

    // 背景
    Rectangle {
        anchors.fill: parent
        color: Tokens.bg
    }

    Item {
        id: welcomePanel
        objectName: "welcomePanel"
        anchors.centerIn: parent
        width: Math.min(620, parent.width - Tokens.spaceXL * 2)
        height: col.implicitHeight

        Column {
            id: col
            width: parent.width
            spacing: Tokens.spaceM

            // 品牌标记
            Rectangle {
                width: 54
                height: 54
                radius: 16
                color: Tokens.accentSoft
                anchors.horizontalCenter: parent.horizontalCenter

                AppIcon {
                    anchors.centerIn: parent
                    name: "grid"
                    size: 30
                    color: Tokens.accent
                }
            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: "图片工作区"
                font.family: Tokens.fontFamily
                font.pixelSize: Tokens.fontTitle2
                font.weight: Font.DemiBold
                color: Tokens.textPrimary
            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: "选择工作目录，开始浏览与筛选照片"
                font.family: Tokens.fontFamily
                font.pixelSize: Tokens.fontBody
                color: Tokens.textSecondary
            }

            Item { width: 1; height: Tokens.spaceXS }

            // 当前工作目录
            Rectangle {
                width: parent.width
                height: 52
                radius: Tokens.radiusM
                color: Tokens.surfaceSunken
                border.width: 1
                border.color: Tokens.separator

                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: Tokens.spaceM
                    anchors.right: parent.right
                    anchors.rightMargin: Tokens.spaceM
                    anchors.verticalCenter: parent.verticalCenter
                    text: root.hasWorkspace ? bridge.workspacePath : "尚未选择工作目录"
                    elide: Text.ElideMiddle
                    font.family: Tokens.fontMono
                    font.pixelSize: Tokens.fontData
                    color: root.hasWorkspace ? Tokens.textPrimary : Tokens.textTertiary
                }
            }

            GlassButton {
                anchors.horizontalCenter: parent.horizontalCenter
                text: "选择工作目录"
                primary: true
                onClicked: if (root.bridge) root.bridge.chooseWorkspace()
            }

            // 最近使用的工作目录（标题 + 操作提示）
            Item {
                width: parent.width
                height: Math.max(recentLabel.implicitHeight, recentHint.implicitHeight)
                visible: root.recentCount > 0

                Text {
                    id: recentLabel
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    text: "最近使用"
                    font.family: Tokens.fontFamily
                    font.pixelSize: Tokens.fontMicro
                    font.weight: Font.DemiBold
                    color: Tokens.textTertiary
                }

                Text {
                    id: recentHint
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    text: "上下滑动 · 右划删除"
                    font.family: Tokens.fontFamily
                    font.pixelSize: Tokens.fontCaption
                    color: Tokens.textTertiary
                }
            }

            // 最近使用列表：超过 5 条时可上下滑动，每行可右划删除
            Item {
                id: recentWrap
                objectName: "recentWrap"
                width: col.width
                height: root.recentCount > 0
                        ? Math.min(root.recentCount, root.recentVisibleRows) * root.recentPitch - root.recentRowGap
                        : 0
                visible: root.recentCount > 0
                // 初始化布局时不播高度动画，避免欢迎页首帧抖一下
                property bool ready: false
                Component.onCompleted: ready = true

                Behavior on height {
                    enabled: recentWrap.ready
                    NumberAnimation {
                        duration: Tokens.durMed
                        easing.type: Easing.BezierSpline
                        easing.bezierCurve: Tokens.easeSettle
                    }
                }

                ListView {
                    id: recentListView
                    objectName: "recentListView"
                    anchors.fill: parent
                    clip: true
                    spacing: root.recentRowGap
                    model: root.recentList
                    boundsBehavior: Flickable.StopAtBounds
                    flickableDirection: Flickable.VerticalFlick
                    interactive: contentHeight > height
                    cacheBuffer: 120

                    // 删除一行后，其余条目平滑上移补位
                    displaced: Transition {
                        NumberAnimation {
                            properties: "y"
                            duration: Tokens.durMed
                            easing.type: Easing.BezierSpline
                            easing.bezierCurve: Tokens.easeSettle
                        }
                    }

                    delegate: RecentRow {
                        required property string modelData
                        width: recentListView.width
                        height: root.recentRowHeight
                        path: modelData
                        onActivated: {
                            if (root.bridge)
                                root.bridge.openWorkspace(path);
                        }
                        onRemoveRequested: {
                            if (root.bridge)
                                root.bridge.removeRecentDir(path);
                        }
                    }
                }

                GlassScrollBar {
                    flickable: recentListView
                    thickness: 4
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    anchors.right: parent.right
                    anchors.rightMargin: -10
                    width: 8
                }
            }

            Item { width: 1; height: Tokens.spaceXS }

            // 取消 / 确认
            Row {
                anchors.horizontalCenter: parent.horizontalCenter
                spacing: Tokens.spaceM

                GlassButton {
                    text: "取消"
                    onClicked: Qt.callLater(function () { Qt.quit(); })
                }

                GlassButton {
                    visible: viewerBridge.lastPhoto !== ""
                    text: "继续上次选片"
                    onClicked: {
                        if (!App.openPath(viewerBridge.lastPhoto))
                            App.hint("上次的照片已移动或无法读取，请选择目录");
                    }
                }
                GlassButton {
                    text: "进入工作区"
                    primary: true
                    enabled: root.hasWorkspace
                    onClicked: root.accepted()
                }
            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                text: "工作目录只是当前的浏览根目录，进入后仍可随时切换到其它文件夹。"
                font.family: Tokens.fontFamily
                font.pixelSize: Tokens.fontCaption
                color: Tokens.textTertiary
            }
        }
    }
}
