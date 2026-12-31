import QtQuick
import QtQuick.Controls
import glass
import review

/*
 * ReviewDialog —— 核对清单（唯一界面：Dock 与查看器底部按钮都走这里）。
 *
 * 结构：
 *   ① 清单卡片：统计条 + 分区列表（每行缩略图 / 名称 / 大小 / 类型 / 撤回）
 *   ② 三步确认改成「逐级弹窗」：
 *        第 1 步「我已核对清单」 → 点完才出现第 2 步
 *        第 2 步「我确认删除这些文件 / 整理这些收藏」 → 点完才出现第 3 步
 *        第 3 步「我明白后果」 → 执行按钮与它一起出现
 * 移动收藏计入删除数量，只有复制收藏时按钮显示「整理收藏」。
 * 步骤状态全部由 ProcessBridge.confirmStep 驱动（0 = 还没开始），
 * 任何一步都能回退，最终确认前不会动任何文件。
 */
Item {
    id: root
    property bool deletionOnly: false

    anchors.fill: parent
    Reveal { id: reviewMotion; shown: root.enabled; enter: 385; exit: 185 }
    visible: enabled || reviewMotion.value > 0
    opacity: reviewMotion.phase(0, .74)

    property var bridge: null
    property var plan: bridge ? bridge.plan : null
    property var preview: bridge ? bridge.deletePreview : null

    property int step: bridge ? Number(bridge.confirmStep) : 0
    readonly property string confirmText: deleteInput.text
    Reveal { id: stepMotion; shown: root.showSteps; enter: 275 }
    onStepChanged: {
        if (step !== 3) deleteInput.clear()
        if (stepMotion.ready && showSteps) stepMotion.replay()
    }
    property bool busy: bridge ? Boolean(bridge.busy) : false
    readonly property string stage: bridge ? String(bridge.stage) : "idle"
    readonly property bool running: root.busy
    readonly property bool finished: stage === "done" || stage === "cancelled"
    readonly property bool showSteps: root.step > 0 || root.finished || root.running
    // 「开始处理」的总开关：处理中、以及取消／完成之后都不允许再开一趟，
    // 否则取消后重跑会在收藏目录里留下重复副本。
    readonly property bool canStartProcessing: root.hasWork && !root.running
                                               && !root.finished
    // 删除前最后确认 / 校验失败：后端在这两个阶段会阻塞等待，必须有界面出口
    readonly property bool awaitingDelete: stage === "await_delete_confirm"
    readonly property bool failedNow: stage === "failed"
    readonly property bool waitingDecision: bridge ? Boolean(bridge.waitingDecision) : false
    // 线程还活着 = 现在不能直接关弹窗（只能先取消）
    readonly property bool processing: bridge ? Boolean(bridge.processing) : false
    readonly property var failures: bridge ? bridge.verifyFailed : []
    readonly property int failureCount: failures ? failures.length : 0
    readonly property int previewTotal: preview ? Number(preview.total || 0) : 0
    readonly property int previewRecycle: preview ? Number(preview.recycle || 0) : 0
    readonly property int previewPermanent: preview ? Number(preview.permanent || 0) : 0
    readonly property string previewBytesText: preview ? String(preview.bytesText || "") : ""

    signal closed()
    property int hoverId: 0
    readonly property bool previewOpen: photoPreview.visible
    function openPreview(mid, hold) {
        if (!showSteps && !processing && mid) photoPreview.show(mid, hold);
    }
    function stepPreview(direction) { photoPreview.step(direction); }
    function closePreview() { photoPreview.close(); }
    onEnabledChanged: {
        if (enabled) forceActiveFocus();
        else { hoverId = 0; closePreview(); }
    }
    Keys.onPressed: event => {
        if (event.key === Qt.Key_Space && !event.isAutoRepeat && hoverId && !previewOpen && !showSteps) {
            openPreview(hoverId, true);
            event.accepted = true;
        }
    }
    Keys.onReleased: event => {
        if (event.key === Qt.Key_Space && !event.isAutoRepeat && photoPreview.temporary) {
            closePreview();
            event.accepted = true;
        }
    }
    ReviewPreview {
        id: photoPreview
        objectName: "reviewPreview"
        anchors.fill: parent
        z: 80
        bridge: root.bridge
        entries: mediaId ? root.deleteEntries.concat(root.favoriteEntries) : []
    }

    readonly property int deleteCount: plan && plan.deleteCount !== undefined
        ? Number(plan.deleteCount) : 0
    readonly property int favoriteCount: plan && plan.favoriteCount !== undefined
        ? Number(plan.favoriteCount) : 0
    readonly property int largeCount: plan && plan.largeCount !== undefined
        ? Number(plan.largeCount) : 0
    readonly property int totalCount: deleteCount + favoriteCount
    readonly property bool hasWork: totalCount > 0
    readonly property bool hasDeletes: recycleCount + permanentCount > 0
    readonly property bool hasFavorites: favoriteCount > 0
    readonly property bool hasLarge: largeCount > 0
    readonly property string limitText: preview ? String(preview.limitText || "") : ""
    readonly property real favoriteBytes: plan && plan.favoriteBytes !== undefined
        ? Number(plan.favoriteBytes) : 0

    // 移动收藏也要确认删除原文件，纯复制则保留原文件。
    readonly property string workSummary: {
        var parts = [];
        if (deleteCount > 0) parts.push("待删除 " + deleteCount);
        if (hasFavorites) parts.push("待归档 " + favoriteCount);
        return parts.join("，");
    }
    readonly property string step2Title: hasDeletes
        ? "第 2 步 · 我确认删除这些文件"
        : "第 2 步 · 我确认" + favVerb + "这些入选照片"
    readonly property string step2Detail: {
        var parts = [];
        if (hasDeletes) parts.push("移入回收站 " + recycleCount + " 项 · 永久删除 " + permanentCount + " 项");
        if (hasFavorites) parts.push("入选照片 " + favoriteCount + " 项（" + formatSize(favoriteBytes) + "）：" + favModeText);
        return parts.join("　·　");
    }
    readonly property string step3Title: hasDeletes
        ? "第 3 步 · 我明白删除后无法恢复"
        : "第 3 步 · 我确认" + favVerb + "这些入选照片"
    readonly property string step3Body: {
        if (hasDeletes)
            return "回收站里的文件还能恢复；超过阈值的大文件会被永久删除，无法找回。"
                   + (hasFavorites ? " 入选照片：" + favBody : "");
        return favBody;
    }

    // 第 3 步的执行按钮文案（保证任何清单都至少有且只有一个执行入口）
    readonly property string step3ActionText: {
        if (permanentCount > 0)
            return "开始处理（回收站 " + recycleCount + " · 永久 " + permanentCount + "）";
        if (recycleCount > 0)
            return "移入回收站（" + recycleCount + "）";
        if (favoriteCount > 0)
            return favVerb + "入选照片（" + favoriteCount + "）";
        return "";
    }

    readonly property var deleteEntries: plan && plan.delete ? plan.delete : []
    readonly property var favoriteEntries: plan && plan.favorite ? plan.favorite : []
    readonly property var largeEntries: plan && plan.large ? plan.large : []

    // 归档动作以每项的复制/移动模式为准，各步使用同一套动作词与目标路径。
    readonly property var favoriteModes: {
        var copy = 0, move = 0;
        for (var i = 0; i < favoriteEntries.length; ++i) {
            if (String((favoriteEntries[i] || {}).mode || "copy") === "move") move += 1;
            else copy += 1;
        }
        return { copy: copy, move: move };
    }
    readonly property string favAction: (favoriteModes.copy > 0 && favoriteModes.move > 0)
        ? "mixed" : (favoriteModes.move > 0 ? "move" : "copy")
    readonly property string favVerb: favAction === "mixed" ? "整理" : favAction === "move" ? "移动" : "复制"
    readonly property string favModeText: favAction === "mixed"
        ? "复制 " + favoriteModes.copy + " 项（保留原文件）与移动 " + favoriteModes.move + " 项（校验通过后删除原文件）"
        : favAction === "move"
        ? "移动归档（先复制并校验，通过后删除原文件）"
        : "复制归档（保留原文件）"
    readonly property string favBody: favAction === "mixed"
        ? "复制项会保留原文件；移动项在复制并校验通过后删除原文件。"
        : favAction === "move"
        ? "文件会移动到归档目录：先复制并校验，通过后删除原文件。"
        : "文件会复制到归档目录，原文件保留在原目录。"
    readonly property var favoriteTargets: {
        var seen = {}, out = [];
        for (var i = 0; i < favoriteEntries.length; ++i) {
            var e = favoriteEntries[i] || {};
            var p = String(e.destDir || e.archiveRoot || "");
            if (!p) continue;
            if (!seen[p]) { seen[p] = true; out.push(p); }
        }
        return out;
    }
    readonly property string favTargetText: {
        var list = favoriteTargets;
        if (!list.length) return "";
        var text = list.slice(0, 3).join("\n");
        if (list.length > 3) text += "\n… 共 " + list.length + " 个目标文件夹";
        return text;
    }

    // 按清单大小 + 阈值算回收站 / 永久删除数量（plan 变化时重算）
    readonly property var delStats: computeStats()
    readonly property int recycleCount: delStats.recycle
    readonly property int permanentCount: delStats.permanent

    readonly property string deleteBytesText: formatSize(delStats.bytes)

    // 步骤指示的统计块（Repeater 数据源）
    function buildStatTiles() {
        var tiles = [];
        if (hasDeletes) {
            tiles.push({ label: "待删除", value: String(recycleCount + permanentCount),
                         hint: recycleCount > 0 ? ("移入回收站 " + recycleCount) : "",
                         tone: "danger" });
            if (hasLarge)
                tiles.push({ label: "大文件", value: String(largeCount),
                             hint: "超 " + (limitText || "阈值"), tone: "warn" });
        }
        if (hasFavorites)
            tiles.push({ label: "待归档", value: String(favoriteCount), hint: "", tone: "mark" });
        if (hasDeletes)
            tiles.push({ label: "删除合计", value: formatSize(delStats.bytes),
                         hint: recycleCount > 0 ? ("回收站 " + recycleCount) : "", tone: "normal" });
        else if (hasFavorites)
            tiles.push({ label: "归档合计", value: formatSize(favoriteBytes),
                         hint: favoriteCount > 0 ? ("共 " + favoriteCount + " 项") : "", tone: "normal" });
        return tiles;
    }
    readonly property var statTiles: buildStatTiles()

    function toneColor(tone) {
        if (tone === "danger")
            return Tokens.danger;
        if (tone === "mark")
            return Tokens.markAmber;
        if (tone === "warn")
            return Tokens.warning;
        return Tokens.textPrimary;
    }

    function computeStats() {
        var del = plan ? (plan.delete || []) : [];
        var fav = plan ? (plan.favorite || []) : [];
        var th = plan && plan.thresholdBytes ? Number(plan.thresholdBytes) : 0;
        var r = 0, p = 0, b = 0;
        // 「移入收藏 N」是移动语义：复制完成后原文件也会被删，所以回收站 /
        // 永久删除的数量与字节数必须把它算进来，否则第 2、3 步报的数字会比
        // 实际删的少，用户会在最后确认时看到对不上的数量。
        var items = del.concat(fav.filter(function (e) {
            return String(e.mode || "") === "move";
        }));
        for (var i = 0; i < items.length; ++i) {
            var sz = Number(items[i].size || 0);
            b += sz;
            if (th > 0 && sz > th) p += 1; else r += 1;
        }
        return { recycle: r, permanent: p, bytes: b };
    }

    // visible 由 MainContent.screen 绑定，直接赋值会让下次打开失效。
    function close() {
        // 只有后台线程真的还在跑才禁止关闭；线程已退出（例如异常兜底的 failed）
        // 必须允许关闭，否则界面会永远卡在那个结果页上。
        if (root.processing) {
            if (root.bridge)
                root.bridge.message = "正在处理，请等待完成或先点取消";
            return;
        }
        deleteInput.clear();
        if (root.bridge)
            root.bridge.resetConfirm();
        root.closed();
    }

    function formatSize(bytes) {
        var b = Number(bytes || 0);
        if (b <= 0) return "0 B";
        var units = ["B", "KB", "MB", "GB", "TB"];
        var i = 0;
        while (b >= 1024 && i < units.length - 1) { b /= 1024; i += 1; }
        return (i === 0 ? b.toFixed(0) : b.toFixed(1)) + " " + units[i];
    }

    // 确认层覆盖清单时独占鼠标事件，防止点到下面的取消标记、关闭等按钮。
    component ModalBlocker: MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.AllButtons
        onWheel: event => event.accepted = true
    }

    // ---------------------------------------------------------------- 遮罩
    Rectangle {
        anchors.fill: parent
        color: Tokens.scrim
        ModalBlocker {}
    }

    // ---------------------------------------------------------------- 主卡片
    Item {
        id: card
        anchors.centerIn: parent
        width: Math.min(920, parent.width - Tokens.spaceXXL * 2)
        height: Math.min(680, parent.height - Tokens.spaceXXL * 2)
        scale: .91 + .09 * reviewMotion.value
        transform: Translate { y: 42 * (1 - reviewMotion.value) }

        GlassSurface {
            anchors.fill: parent
            radius: Tokens.radiusXL
            backdrop: null
            blurEnabled: false
            flatColor: Tokens.surface
            rimColor: Tokens.separator
            elevation: 18
        }

        // ============================================================ 标题栏
        Item {
            id: header
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.margins: Tokens.spaceXL
            height: 54

            Column {
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                spacing: 3
                Text {
                    text: "核对清单"
                    font.family: Tokens.fontFamily
                    font.pixelSize: Tokens.fontTitle
                    font.weight: Font.DemiBold
                    color: Tokens.textPrimary
                }
                Text {
                    text: root.hasWork
                          ? ("当前目录全部待处理文件 " + root.totalCount + " 项，含筛选外文件。配对文件需分别撤回。")
                          : "当前没有待处理的照片"
                    font.family: Tokens.fontFamily
                    font.pixelSize: Tokens.fontFootnote
                    color: Tokens.textSecondary
                }
            }

            GlassButton {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                width: 30
                height: 30
                text: ""
                icon: "close"
                iconSize: 14
                horizontalPadding: 0
                verticalPadding: 0
                onClicked: {
                    if (root.bridge && root.bridge.processing) {
                        root.bridge.cancel();
                        return;
                    }
                    root.close();
                }
            }
        }

        // ============================================================ 统计条
        Row {
            id: stats
            anchors.top: header.bottom
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.margins: Tokens.spaceXL
            anchors.topMargin: Tokens.spaceS
            height: 64
            spacing: Tokens.spaceS

            Repeater {
                model: root.statTiles
                delegate: Rectangle {
                    id: tile
                    required property var modelData
                    width: (stats.width - stats.spacing * Math.max(0, root.statTiles.length - 1))
                           / Math.max(1, root.statTiles.length)
                    height: stats.height
                    radius: Tokens.radiusM
                    color: Tokens.surfaceAlt
                    border.width: 1
                    border.color: Tokens.separator

                    Column {
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.leftMargin: Tokens.spaceM
                        anchors.rightMargin: Tokens.spaceM
                        spacing: 2

                        Text {
                            text: String(tile.modelData.label || "")
                            font.family: Tokens.fontFamily
                            font.pixelSize: Tokens.fontCaption
                            color: Tokens.textSecondary
                        }
                        Row {
                            spacing: 6
                            Text {
                                text: String(tile.modelData.value || "0")
                                font.family: Tokens.fontMono
                                font.pixelSize: Tokens.fontTitle3
                                font.weight: Font.DemiBold
                                color: root.toneColor(String(tile.modelData.tone || ""))
                            }
                            Text {
                                anchors.bottom: parent.bottom
                                anchors.bottomMargin: 3
                                text: String(tile.modelData.hint || "")
                                elide: Text.ElideRight
                                width: Math.min(implicitWidth, tile.width - 40)
                                font.family: Tokens.fontFamily
                                font.pixelSize: Tokens.fontCaption
                                color: Tokens.textTertiary
                            }
                        }
                    }
                }
            }
        }

        // ============================================================ 清单区
        Item {
            id: body
            opacity: reviewMotion.phase(.3, .9)
            transform: Translate { y: 25 * (1 - reviewMotion.value) }
            anchors.top: stats.bottom
            anchors.topMargin: Tokens.spaceM
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: footer.top
            anchors.margins: Tokens.spaceXL
            anchors.bottomMargin: Tokens.spaceS
            clip: true

            Flickable {
                anchors.fill: parent
                contentHeight: sections.implicitHeight + Tokens.spaceL
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                Column {
                    id: sections
                    width: parent.width
                    spacing: Tokens.spaceL

                    // 空清单提示
                    Item {
                        width: parent.width
                        height: 180
                        visible: !root.hasWork
                        Column {
                            anchors.centerIn: parent
                            spacing: Tokens.spaceS
                            AppIcon {
                                anchors.horizontalCenter: parent.horizontalCenter
                                name: "check"
                                size: 26
                                color: Tokens.textTertiary
                            }
                            Text {
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: root.deletionOnly ? "没有待删除的照片" : "没有待处理的照片"
                                font.family: Tokens.fontFamily
                                font.pixelSize: Tokens.fontTitle3
                                color: Tokens.textPrimary
                            }
                            Text {
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: root.deletionOnly ? "标记为「排除」的照片会出现在这里" : "在照片工作区框选后标记「排除」或「入选」，回这里统一核对"
                                font.family: Tokens.fontFamily
                                font.pixelSize: Tokens.fontFootnote
                                color: Tokens.textSecondary
                            }
                        }
                    }

                    ReviewSection {
                        onHoverPhoto: mid => root.hoverId = mid
                        onPreviewRequested: mid => root.openPreview(mid, false)
                        width: sections.width
                        visible: root.deleteCount > 0
                        title: "待删除"
                        subtitle: "将移入回收站或永久删除"
                        entries: root.deleteEntries
                        onUnmarkRequested: function (path) {
                            if (root.bridge) root.bridge.unmark(path);
                        }
                    }

                    ReviewSection {
                        onHoverPhoto: mid => root.hoverId = mid
                        onPreviewRequested: mid => root.openPreview(mid, false)
                        width: sections.width
                        visible: root.hasFavorites
                        title: "待归档"
                        subtitle: "复制会保留原文件，移动会在校验通过后删除原文件"
                        entries: root.favoriteEntries
                        showDest: true
                        onUnmarkRequested: function (path) {
                            if (root.bridge) root.bridge.unmark(path);
                        }
                    }

                    ReviewSection {
                        onHoverPhoto: mid => root.hoverId = mid
                        onPreviewRequested: mid => root.openPreview(mid, false)
                        width: sections.width
                        visible: root.hasLarge
                        title: "大文件"
                        subtitle: root.deletionOnly ? "超过阈值的文件需要单独授权" : "超过阈值的文件需要单独授权，复制入选照片会保留原文件"
                        entries: root.largeEntries
                        warn: root.hasLarge
                        onUnmarkRequested: function (path) {
                            if (root.bridge) root.bridge.unmark(path);
                        }
                    }
                }
            }
        }

        // ============================================================ 底部
        Item {
            id: footer
            opacity: reviewMotion.phase(.42, .96)
            transform: Translate { y: 38 * (1 - reviewMotion.value) }
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.margins: Tokens.spaceXL
            height: 52

            Rectangle {
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                height: 1
                color: Tokens.separator
            }

            Text {
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                text: root.running ? (root.bridge ? String(root.bridge.stageText || "") : "")
                                  : (root.hasWork ? "上面就是这次要处理的全部文件"
                                                  : "标记照片后回来核对")
                font.family: Tokens.fontFamily
                font.pixelSize: Tokens.fontFootnote
                color: root.running ? Tokens.accent : Tokens.textTertiary
            }

            Row {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: Tokens.spaceS

                GlassButton {
                    text: root.finished ? "完成" : (root.running ? "取消处理" : "取消")
                    onClicked: {
                        if (root.bridge && root.bridge.processing) {
                            root.bridge.cancel();
                            return;
                        }
                        root.close();
                    }
                }
                GlassButton {
                    text: "下一步，确认处理"
                    primary: true
                    enabled: root.canStartProcessing
                    onClicked: {
                        if (!root.bridge)
                            return;
                        // 从第 1 步开始；已走过步骤时回到第 1 步重新看
                        if (root.bridge.confirmStep < 1)
                            root.bridge.confirmAt(1);
                        else
                            root.bridge.confirmTo(1);
                    }
                }
            }
        }

        // ============================================================ 逐级确认弹窗
        Item {
            id: stepLayer
            anchors.fill: parent
            visible: root.showSteps
            z: 20

            Rectangle {
                anchors.fill: parent
                radius: Tokens.radiusXL
                color: Qt.rgba(0, 0, 0, Tokens.dark ? 0.55 : 0.38)
                ModalBlocker {}
            }

            Item {
                id: stepCard
                anchors.centerIn: parent
                width: Math.min(560, parent.width - Tokens.spaceXXL * 2)
                height: stepCol.implicitHeight + Tokens.spaceXL * 2
                opacity: root.showSteps ? 1.0 : 0.0
                scale: root.showSteps ? 1.0 : 0.97
                transformOrigin: Item.Center

                Behavior on opacity { NumberAnimation { duration: Tokens.durFast } }
                Behavior on scale {
                    NumberAnimation {
                        duration: Tokens.durMed
                        easing.type: Easing.BezierSpline
                        easing.bezierCurve: Tokens.easeBack
                    }
                }

                // 实心卡片 + 真正的柔和投影（玻璃组件自带 elevation，不再是硬边灰环）
                GlassSurface {
                    anchors.fill: parent
                    radius: Tokens.radiusL
                    backdrop: null
                    blurEnabled: false
                    flatColor: Tokens.surfaceRaised
                    rimColor: Tokens.borderStrong
                    elevation: 20
                }

                Column {
                    id: stepCol
                    opacity: .15 + .85 * stepMotion.value
                    transform: Translate { y: 18 * (1 - stepMotion.value) }
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.margins: Tokens.spaceXL
                    spacing: Tokens.spaceM

                    // ---- 步骤指示 ----
                    Row {
                        spacing: 4
                        Repeater {
                            model: 3
                            delegate: Rectangle {
                                required property int index
                                width: 20
                                height: 20
                                radius: 10
                                opacity: root.running ? 0.55 : 1.0
                                color: root.step > index ? Tokens.accent
                                         : (root.step === index + 1 ? Tokens.accentSoft : Tokens.fill)
                                border.width: 1
                                border.color: root.step > index ? Tokens.accent : Tokens.separator
                                Text {
                                    anchors.centerIn: parent
                                    text: root.step > index ? "✓" : String(index + 1)
                                    font.family: Tokens.fontFamily
                                    font.pixelSize: Tokens.fontCaption
                                    color: root.step > index ? Tokens.accentText : Tokens.textSecondary
                                }
                            }
                        }
                    }

                    // ---- 第 1 步 ----
                    Column {
                        width: parent.width
                        spacing: Tokens.spaceS
                        visible: root.step === 1
                        Text {
                            text: "第 1 步 · 我已核对清单"
                            font.family: Tokens.fontFamily
                            font.pixelSize: Tokens.fontTitle3
                            font.weight: Font.DemiBold
                            color: Tokens.textPrimary
                        }
                        Text {
                            width: parent.width
                            wrapMode: Text.WordWrap
                            text: "这次一共处理 " + root.totalCount + " 项：" + root.workSummary + "。"
                            font.family: Tokens.fontFamily
                            font.pixelSize: Tokens.fontBody
                            color: Tokens.textSecondary
                        }
                        Text {
                            width: parent.width
                            wrapMode: Text.WordWrap
                            text: "名单不对：先点下方「上一步」退回清单，再点每行右侧的 × 撤回；也可以关掉弹窗回工作区重新标记。"
                            font.family: Tokens.fontFamily
                            font.pixelSize: Tokens.fontFootnote
                            color: Tokens.textTertiary
                        }
                    }

                    // ---- 第 2 步 ----
                    Column {
                        width: parent.width
                        spacing: Tokens.spaceS
                        visible: root.step === 2

                        Text {
                            text: root.step2Title
                            font.family: Tokens.fontFamily
                            font.pixelSize: Tokens.fontTitle3
                            font.weight: Font.DemiBold
                            color: Tokens.textPrimary
                        }
                        Column {
                            width: parent.width
                            spacing: 3
                            Text {
                                width: parent.width
                                text: "所在位置：" + ((App && App.currentFolder) ? App.currentFolder : "当前工作目录")
                                elide: Text.ElideMiddle
                                font.family: Tokens.fontMono
                                font.pixelSize: Tokens.fontData
                                color: Tokens.textSecondary
                            }
                            Text {
                                width: parent.width
                                wrapMode: Text.WordWrap
                                text: root.step2Detail
                                font.family: Tokens.fontMono
                                font.pixelSize: Tokens.fontData
                                color: (root.hasDeletes && root.permanentCount > 0)
                                       ? Tokens.warning : Tokens.textSecondary
                            }
                            Text {
                                visible: root.hasFavorites && root.favTargetText !== ""
                                width: parent.width
                                wrapMode: Text.WordWrap
                                text: "归档目标：\n" + root.favTargetText
                                font.family: Tokens.fontMono
                                font.pixelSize: Tokens.fontData
                                color: Tokens.textSecondary
                            }
                        }

                        Row {
                            spacing: Tokens.spaceS
                            visible: root.hasLarge
                            GlassSwitch {
                                checked: root.bridge ? root.bridge.largeApproved : false
                                onToggled: function (v) {
                                    if (root.bridge) root.bridge.setLargeApproved(v);
                                }
                            }
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                width: stepCard.width - Tokens.spaceXL * 2 - 52
                                wrapMode: Text.WordWrap
                                text: "我确认处理超过 " + (root.limitText || "阈值") + " 的大文件"
                                      + (root.permanentCount ? "，其中 " + root.permanentCount + " 个原文件将永久删除" : "")
                                font.family: Tokens.fontFamily
                                font.pixelSize: Tokens.fontFootnote
                                color: Tokens.textPrimary
                            }
                        }
                    }

                    // ---- 第 3 步 ----
                    Column {
                        width: parent.width
                        spacing: Tokens.spaceS
                        visible: root.step === 3 && root.stage === "idle"

                        Text {
                            text: root.step3Title
                            font.family: Tokens.fontFamily
                            font.pixelSize: Tokens.fontTitle3
                            font.weight: Font.DemiBold
                            color: root.hasDeletes ? Tokens.danger : Tokens.textPrimary
                        }
                        Text {
                            width: parent.width
                            wrapMode: Text.WordWrap
                            text: root.step3Body
                            font.family: Tokens.fontFamily
                            font.pixelSize: Tokens.fontBody
                            color: Tokens.textSecondary
                        }

                        Row {
                            spacing: Tokens.spaceS
                            visible: root.permanentCount > 0
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: "输入 DELETE："
                                font.family: Tokens.fontFamily
                                font.pixelSize: Tokens.fontFootnote
                                color: Tokens.textSecondary
                            }
                            Rectangle {
                                width: 150
                                height: 30
                                radius: Tokens.radius5
                                color: Tokens.surfaceSunken
                                border.width: 1
                                border.color: root.confirmText === "DELETE" ? Tokens.danger : Tokens.separator
                                TextInput {
                                    id: deleteInput
                                    Keys.onEscapePressed: event => {
                                        if (root.stage === "idle" && root.step > 0)
                                            root.bridge.confirmTo(root.step - 1);
                                        root.forceActiveFocus();
                                        event.accepted = true;
                                    }
                                    objectName: "deleteConfirmInput"
                                    anchors.fill: parent
                                    anchors.leftMargin: 8
                                    anchors.rightMargin: 8
                                    verticalAlignment: Text.AlignVCenter
                                    font.family: Tokens.fontMono
                                    font.pixelSize: Tokens.fontData
                                    color: Tokens.textPrimary
                                    selectByMouse: true
                                }
                            }
                        }
                    }

                    // ---- 进度 / 结果 ----
                    Column {
                        width: parent.width
                        spacing: 4
                        visible: root.running || root.finished
                        Rectangle {
                            width: parent.width
                            height: 4
                            radius: 2
                            color: Tokens.surfaceSunken
                            Rectangle {
                                width: parent.width * (root.bridge ? Number(root.bridge.progress || 0) : 0)
                                height: parent.height
                                radius: 2
                                color: Tokens.accent
                                Behavior on width { NumberAnimation { duration: Tokens.durFast } }
                            }
                        }
                        Text {
                            width: parent.width
                            text: root.bridge ? String(root.bridge.message || root.bridge.stageText || "") : ""
                            wrapMode: Text.Wrap
                            font.family: Tokens.fontFamily
                            font.pixelSize: Tokens.fontFootnote
                            color: Tokens.textSecondary
                        }
                        // 正在处理的文件名 + 计数：只显示阶段文案时，大文件夹里
                        // 用户看不出「卡在哪一张」。
                        Text {
                            width: parent.width
                            visible: root.bridge && String(root.bridge.currentFile || "") !== ""
                            text: root.bridge
                                  ? (String(root.bridge.currentFile || "")
                                     + (Number(root.bridge.progressTotal || 0) > 0
                                        ? ("　" + Number(root.bridge.progressDone || 0)
                                           + " / " + Number(root.bridge.progressTotal))
                                        : ""))
                                  : ""
                            elide: Text.ElideMiddle
                            font.family: Tokens.fontFamily
                            font.pixelSize: Tokens.fontFootnote
                            color: Tokens.textTertiary
                        }
                    }

                    // ---- 步骤按钮 ----
                    // 「上一步」靠左，其余动作按钮靠右
                    GlassButton {
                        text: "上一步"
                        visible: root.step > 0 && !root.running && !root.finished
                        fontSize: Tokens.fontFootnote
                        onClicked: {
                            if (!root.bridge)
                                return;
                            root.bridge.confirmTo(root.bridge.confirmStep - 1);
                        }
                    }

                    Row {
                        anchors.right: parent.right
                        spacing: Tokens.spaceS

                        GlassButton {
                            visible: root.step === 1
                            text: "我已核对清单"
                            primary: true
                            enabled: !root.running
                            onClicked: { if (root.bridge) root.bridge.confirmAt(2); }
                        }
                        GlassButton {
                            visible: root.step === 2
                            text: root.hasDeletes ? "我确认删除这些文件" : "我确认整理这些入选照片"
                            danger: root.hasDeletes
                            enabled: !root.running && (!root.hasLarge
                                                       || (root.bridge && root.bridge.largeApproved))
                            onClicked: { if (root.bridge) root.bridge.confirmAt(3); }
                        }
                        // 第 3 步：确认文字与执行按钮一起出现（文案由 step3ActionText 统一给出）
                        GlassButton {
                            objectName: "startProcessingButton"
                            visible: root.step === 3 && root.stage === "idle" && root.step3ActionText !== ""
                            text: root.step3ActionText
                            primary: root.permanentCount === 0
                            danger: root.permanentCount > 0
                            // 处理中再点只会收到「已经在处理中」，直接禁掉避免误导
                            enabled: !root.running
                                     && (root.bridge ? root.bridge.canStart : false)
                                     && (root.permanentCount === 0
                                         || root.confirmText === "DELETE")
                            onClicked: { if (root.bridge) root.bridge.startProcessing(); }
                        }
                        GlassButton {
                            visible: root.running && !root.awaitingDelete && !root.failedNow
                            text: "取消处理"
                            onClicked: if (root.bridge) root.bridge.cancel()
                        }
                        GlassButton {
                            visible: root.finished
                            text: "完成"
                            primary: true
                            onClicked: root.close()
                        }
                    }
                }
            }
        }

        // ============================================================ 删除前最后确认
        // 后端在 await_delete_confirm 阶段会一直等 confirmDelete()，这里给出
        // 真实数字与「确认删除 / 取消」两个出口，缺了它整个流程会卡死。
        Item {
            id: deleteConfirmLayer
            anchors.fill: parent
            visible: root.awaitingDelete
            z: 30

            Rectangle {
                anchors.fill: parent
                radius: Tokens.radiusXL
                color: Qt.rgba(0, 0, 0, Tokens.dark ? 0.6 : 0.42)
                ModalBlocker {}
            }

            Item {
                id: deleteConfirmCard
                anchors.centerIn: parent
                width: Math.min(520, parent.width - Tokens.spaceXXL * 2)
                height: dcCol.implicitHeight + Tokens.spaceXL * 2

                GlassSurface {
                    anchors.fill: parent
                    radius: Tokens.radiusL
                    backdrop: null
                    blurEnabled: false
                    flatColor: Tokens.surfaceRaised
                    rimColor: Tokens.borderStrong
                    elevation: 22
                }

                Column {
                    id: dcCol
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.margins: Tokens.spaceXL
                    spacing: Tokens.spaceM

                    Text {
                        width: parent.width
                        wrapMode: Text.WordWrap
                        text: "最后确认 · 即将删除 " + root.previewTotal + " 个文件"
                        font.family: Tokens.fontFamily
                        font.pixelSize: Tokens.fontTitle3
                        font.weight: Font.DemiBold
                        color: Tokens.danger
                    }
                    Text {
                        width: parent.width
                        wrapMode: Text.WordWrap
                        text: "移入回收站 " + root.previewRecycle + " 项（可恢复）　·　永久删除 "
                              + root.previewPermanent + " 项（超过 " + root.limitText
                              + "，无法找回）"
                        font.family: Tokens.fontMono
                        font.pixelSize: Tokens.fontData
                        color: Tokens.textPrimary
                    }
                    Text {
                        width: parent.width
                        wrapMode: Text.WordWrap
                        text: "合计 " + root.previewBytesText + "。"
                              + (root.hasFavorites ? "移动入选照片前会再次检查副本。" : "")
                        font.family: Tokens.fontFamily
                        font.pixelSize: Tokens.fontFootnote
                        color: Tokens.textSecondary
                    }
                    Text {
                        width: parent.width
                        visible: root.previewPermanent > 0
                        wrapMode: Text.WordWrap
                        text: "永久删除的部分找不回来，请再核对一遍上面的清单。"
                        font.family: Tokens.fontFamily
                        font.pixelSize: Tokens.fontFootnote
                        color: Tokens.warning
                    }

                    Row {
                        anchors.right: parent.right
                        spacing: Tokens.spaceS
                        GlassButton {
                            text: "取消"
                            onClicked: { if (root.bridge) root.bridge.cancel(); }
                        }
                        GlassButton {
                            text: "确认删除"
                            danger: true
                            onClicked: { if (root.bridge) root.bridge.confirmDelete(); }
                        }
                    }
                }
            }
        }

        // ============================================================ 校验失败处理
        // 后端在 failed 阶段等 skipFailedAndContinue() / retryVerify()；
        // 异常兜底导致的 failed（线程已退出）只给「关闭」。
        Item {
            id: failedLayer
            anchors.fill: parent
            visible: root.failedNow
            z: 31

            Rectangle {
                anchors.fill: parent
                radius: Tokens.radiusXL
                color: Qt.rgba(0, 0, 0, Tokens.dark ? 0.6 : 0.42)
                ModalBlocker {}
            }

            Item {
                id: failedCard
                anchors.centerIn: parent
                width: Math.min(560, parent.width - Tokens.spaceXXL * 2)
                height: failCol.implicitHeight + Tokens.spaceXL * 2

                GlassSurface {
                    anchors.fill: parent
                    radius: Tokens.radiusL
                    backdrop: null
                    blurEnabled: false
                    flatColor: Tokens.surfaceRaised
                    rimColor: Tokens.borderStrong
                    elevation: 22
                }

                Column {
                    id: failCol
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.margins: Tokens.spaceXL
                    spacing: Tokens.spaceM

                    Text {
                        width: parent.width
                        wrapMode: Text.WordWrap
                        text: root.waitingDecision
                              ? ("有 " + root.failureCount + " 个文件校验未通过，已停止处理")
                              : "处理过程中出错，已停止"
                        font.family: Tokens.fontFamily
                        font.pixelSize: Tokens.fontTitle3
                        font.weight: Font.DemiBold
                        color: Tokens.warning
                    }
                    Text {
                        width: parent.width
                        wrapMode: Text.WordWrap
                        text: root.waitingDecision
                              ? "未通过校验的文件会保留原件和标记。"
                              : (root.bridge ? root.bridge.message : "")
                        font.family: Tokens.fontFamily
                        font.pixelSize: Tokens.fontFootnote
                        color: Tokens.textSecondary
                    }

                    Item {
                        width: parent.width
                        height: Math.min(180, Math.max(1, root.failureCount) * 40)
                        visible: root.failureCount > 0
                        clip: true
                        Flickable {
                            anchors.fill: parent
                            contentHeight: failList.implicitHeight
                            clip: true
                            boundsBehavior: Flickable.StopAtBounds
                            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
                            Column {
                                id: failList
                                width: parent.width
                                Repeater {
                                    model: root.failures
                                    delegate: Column {
                                        required property var modelData
                                        property var entry: modelData
                                        width: failList.width
                                        spacing: 2
                                        Text {
                                            width: parent.width
                                            elide: Text.ElideMiddle
                                            text: String(entry.name || entry.path || "")
                                            font.family: Tokens.fontFamily
                                            font.pixelSize: Tokens.fontFootnote
                                            color: Tokens.textPrimary
                                        }
                                        Text {
                                            width: parent.width
                                            wrapMode: Text.WordWrap
                                            text: String(entry.error || "校验未通过")
                                            font.family: Tokens.fontMono
                                            font.pixelSize: Tokens.fontCaption
                                            color: Tokens.danger
                                        }
                                    }
                                }
                            }
                        }
                    }

                    Row {
                        anchors.right: parent.right
                        spacing: Tokens.spaceS
                        GlassButton {
                            visible: root.waitingDecision
                            text: "取消并保留源文件"
                            onClicked: { if (root.bridge) root.bridge.cancel(); }
                        }
                        GlassButton {
                            visible: root.waitingDecision
                            text: "跳过失败项继续"
                            onClicked: { if (root.bridge) root.bridge.skipFailedAndContinue(); }
                        }
                        GlassButton {
                            visible: root.waitingDecision
                            text: "重新复制并校验"
                            primary: true
                            onClicked: { if (root.bridge) root.bridge.retryVerify(); }
                        }
                        GlassButton {
                            visible: !root.waitingDecision
                            text: "关闭"
                            primary: true
                            onClicked: root.close()
                        }
                    }
                }
            }
        }
    }
}
