import QtQuick
import QtQuick.Controls
import glass
import canvas
import workspace
import viewer
import settings
import review
import welcome
import dock

/*
 * 主界面内容（根是 Item，可被 QQuickWidget 直接加载做离屏渲染）。
 *
 * 统一模式架构：
 *   - WelcomeView ：工作目录选择页
 *   - WorkspaceView：照片工作区（普通浏览，一屏完成）
 *   - ViewerView  ：沉浸式看图器
 *   - SettingsDialog：独立设置弹窗（云端 AI 审片界面已临时下线）
 *   - ReviewDialog  ：三步核对清单弹窗
 */
Item {
    id: root

    // ---------------------------------------------------------------- 状态
    property string screen: "welcome"
    property bool settingsDialogOpen: false
    // 打开核对清单前所在的界面（关闭后回到这里）
    property string reviewReturnScreen: "canvas"
    property string pendingFolder: ""
    property int focusMediaId: 0
    property string viewerFolder: ""
    property string pendingOpenFile: ""

    readonly property bool acceptsDrop: screen !== "review" && !settingsDialog.visible
                                        && !workspaceView.activeDialog && processBridge !== null && !processBridge.processing
    function openDroppedPath(raw) {
        if (!acceptsDrop) return false;
        // 先取消旧的待打开请求。命中目录缓存时，openPath 返回前可能已经打开了图片。
        root.pendingFolder = "";
        root.pendingOpenFile = "";
        root.focusMediaId = 0;
        return appBridge.openPath(raw);
    }

    function openSettings(sectionId) {
        if (root.screen === "review") {
            if (processBridge.processing)
                return;
            reviewDialog.close();
        }
        root.settingsDialogOpen = true;
        settingsDialog.open(sectionId || "");
    }

    function closeSettings() {
        if (settingsBridge && settingsBridge.capturing !== "")
            settingsBridge.cancelCapture();
        // 由 SettingsDialog 播放收起动画，动画结束后再发出 closed 复位状态
        settingsDialog.close();
        root.settingsDialogOpen = false;
    }

    function setScreen(name) {
        if (root.screen === name)
            return;
        if (root.settingsDialogOpen)
            root.closeSettings();
        root.screen = name;
        // 进入查看器时复位「已看完」面板，避免它盖在图上且不自动消失
        if (name === "viewer" && viewerBridge)
            viewerBridge.resetFinished();
    }

    // 各层的可见性 / 缩放 / 位移由当前屏幕决定，切换带淡入与轻微缩放过渡
    readonly property bool _canvasOn: screen === "canvas" || screen === "review"
    readonly property bool _viewerOn: screen === "viewer"
    readonly property bool _welcomeOn: screen === "welcome"

    function applyScreen() {
        appBridge.activeScreen = settingsDialogOpen ? "settings" : screen;
    }

    onScreenChanged: applyScreen()
    onSettingsDialogOpenChanged: applyScreen()

    // 打开核对清单（弹窗）：屏幕状态记为 review，Esc / 关闭回到进来之前的界面
    function openReview(returnTo) {
        if (root.screen === "review")
            return;
        if (root.settingsDialogOpen)
            root.closeSettings();
        root.reviewReturnScreen = (typeof returnTo === "string" && returnTo !== "")
            ? returnTo
            : (root.screen === "viewer" ? "viewer" : "canvas");
        if (processBridge) {
            processBridge.setReviewVisible(true);
            processBridge.refresh();
        }
        root.setScreen("review");
    }

    // 关闭核对清单：按「从哪来回哪去」处理，并刷新受影响的列表
    function closeReview() {
        var wasFinished = processBridge
            && (processBridge.stage === "done" || processBridge.stage === "cancelled"
                || processBridge.stage === "failed");
        // 收尾刷新里的任何一步抛错都不能把界面留在弹窗态：
        // screen 停在 "review" 时整个工作区是 enabled=false，所有按钮点不动、
        // 列表也滑不动，用户看到的就是「文件删完软件直接卡死」。
        if (wasFinished) {
            try {
                root.refreshAfterProcess();
                if (processBridge)
                    processBridge.refresh();
            } catch (e) {
                console.warn("closeReview: 收尾刷新失败，已直接返回工作区", e);
            }
        } else {
            try {
                root.refreshCanvas();
            } catch (e) {
                console.warn("closeReview: 刷新工作区失败", e);
            }
        }
        processBridge.setReviewVisible(false);
        var back = root.reviewReturnScreen;
        root.reviewReturnScreen = "canvas";
        if (wasFinished) {
            root.setScreen("canvas");
            return;
        }
        if (back === "viewer") viewerBridge.refreshMarks();
        root.setScreen(back === "viewer" && appBridge.mediaModel.count > 0 ? "viewer" : "canvas");
    }

    // ---------------------------------------------------------------- 背景
    Wallpaper {
        id: appWallpaper
        anchors.fill: parent
    }

    // ---------------------------------------------------------------- 内容区
    Item {
        id: contentArea
        anchors.fill: parent

        // ---------------------------------------------------------------- 工作区（云端 AI 审片界面已临时下线）
        Item {
            id: canvasLayer
            objectName: "canvasLayer"
            anchors.fill: parent
            transformOrigin: Item.Center
            opacity: root._canvasOn ? 1.0 : 0.0
            scale: root._canvasOn ? 1.0 : 0.98
            visible: root._canvasOn || opacity > 0.01
            enabled: root.screen === "canvas" && !settingsDialog.visible

            Behavior on opacity {
                NumberAnimation {
                    duration: Tokens.durMed
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: Tokens.easeEmphasized
                }
            }
            Behavior on scale {
                NumberAnimation {
                    duration: Tokens.durMed
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: Tokens.easeEmphasized
                }
            }

            WorkspaceView {
                id: workspaceView
                anchors.fill: parent
                onScreen: root.screen === "canvas"
                onOpenSettingsRequested: function (sectionId) {
                    root.openSettings(sectionId);
                }
                onReviewRequested: root.openReview("canvas")
                onGroupRequested: function(mid, members, compare) {
                    if (root.openSequenceInViewer(mid, members) && compare)
                        viewerView.startComparison()
                }
                onSequenceRequested: function(ids, compare) {
                    if (ids.length && root.openSequenceInViewer(ids[0], ids) && compare)
                        viewerView.startComparison();
                }
                onPhotoActivated: function (mediaId) {
                    if (root.openMediaInViewer(mediaId))
                        return;
                    root.focusMediaId = Number(mediaId);
                    root.openFolderInViewer(appBridge.currentFolder);
                }
            }
        }

        // ---------------------------------------------------------------- 查看器
        Item {
            id: viewerLayer
            objectName: "viewerLayer"
            anchors.fill: parent
            z: 10
            property real reveal: root._viewerOn ? 1 : 0
            opacity: Math.min(1, reveal * 1.45)
            visible: root._viewerOn || reveal > 0.001
            enabled: root._viewerOn && !settingsDialog.visible
            Behavior on reveal {
                NumberAnimation {
                    duration: root._viewerOn ? 420 : 300
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: [0.25, 0.1, 0.2, 1, 1, 1]
                }
            }

            ViewerView {
                id: viewerView
                reveal: viewerLayer.reveal
                anchors.fill: parent
                bridge: viewerBridge
                markedCount: appBridge && appBridge.mediaModel ? appBridge.mediaModel.markedCount : 0
                onCloseRequested: root.setScreen("canvas")
                onReviewRequested: root.openReview()
            }
        }
    }

    // ---------------------------------------------------------------- 启动：工作目录选择层
    Item {
        id: welcomeLayer
        objectName: "welcomeLayer"
        anchors.fill: parent
        z: 30
        opacity: root._welcomeOn ? 1.0 : 0.0
        visible: root._welcomeOn || opacity > 0.01
        enabled: root._welcomeOn

        Behavior on opacity {
            NumberAnimation {
                duration: Tokens.durMed
                easing.type: Easing.BezierSpline
                easing.bezierCurve: Tokens.easeEmphasized
            }
        }

        MouseArea { anchors.fill: parent }

        WelcomeView {
            anchors.fill: parent
            onAccepted: {
                if (App)
                    App.enterWorkspace();
                else
                    root.setScreen("canvas");
            }
        }
    }

    // ---------------------------------------------------------------- 右下角悬浮工具坞
    MouseArea {
        id: dockBackdrop
        anchors.fill: parent
        z: 35
        visible: dock.expanded && root.screen !== "welcome" && !root.settingsDialogOpen
        onPressed: dock.expanded = false
    }

    Dock {
        id: dock
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.rightMargin: Tokens.spaceL
        anchors.bottomMargin: Tokens.spaceL + 30
        z: 40
        backdrop: appWallpaper
        badgeCount: appBridge && appBridge.mediaModel ? appBridge.mediaModel.markedCount : 0
        visible: root.screen === "canvas" && !root.settingsDialogOpen && !workspaceView.activeDialog
        enabled: visible

        onReviewRequested: {
            root.closeSettings();
            root.openReview();
        }
        onViewerRequested: {
            var model = appBridge ? appBridge.mediaModel : null;
            if (!model || model.count <= 0) {
                appBridge.hint("当前目录没有可查看的照片");
                return;
            }
            if (root.screen === "viewer" && viewerBridge
                    && String((viewerBridge.current || {}).path || "") !== "")
                return;
            var ids = workspaceView.browseIds();
            if (!ids.length) {
                appBridge.hint("当前筛选条件下没有照片");
                return;
            }
            var resume = viewerBridge.resumeId();
            root.openSequenceInViewer(ids.indexOf(resume) >= 0 ? resume : ids[0], ids);
        }
        onUndoRequested: {
            if (viewerBridge)
                viewerBridge.undoWorkspace();
        }
        onSettingsRequested: {
            root.openSettings("appearance");
        }
        onMarkDeleteRequested: {
            if (root.screen === "viewer" && viewerBridge) {
                viewerBridge.markDelete();
                return;
            }
            if (workspaceView) {
                if (Number(workspaceView.selectionCount) <= 0
                        && String(workspaceView.focusedFolder || "") === "") {
                    appBridge.hint("先选中照片或文件夹，再点「标记待删除」");
                    return;
                }
                workspaceView.deleteSelected();
            }
        }
        onSelectAllRequested: {
            if (root.screen !== "canvas")
                root.setScreen("canvas");
            if (workspaceView)
                workspaceView.selectAll();
        }
    }

    // ---------------------------------------------------------------- 流程
    function openMediaInViewer(mediaId) {
        return root.openSequenceInViewer(mediaId, workspaceView.browseIds());
    }

    function openSequenceInViewer(mediaId, sequence) {
        if (!appBridge || !appBridge.mediaModel)
            return false;
        var model = appBridge.mediaModel;
        if (model.loading || model.count <= 0)
            return false;
        var id = Number(mediaId);
        var row = model.indexOfMediaId(id);
        if (row < 0)
            return false;
        var path = model.pathOfMediaId(id);
        var folder = String(model.folderPath || "");
        if (path === "" || folder === "")
            return false;
        root.viewerFolder = folder;
        root.pendingFolder = "";
        root.pendingOpenFile = "";
        root.focusMediaId = 0;
        var ids = sequence || workspaceView.browseIds();
        if (!viewerBridge.openSequence(ids, id))
            return false;
        root.setScreen("viewer");
        return true;
    }

    function openFolderInViewer(path) {
        var folder = String(path || "");
        if (folder === "")
            return;
        if (folder === root.viewerFolder && root.screen === "viewer") {
            if (root.focusMediaId > 0) {
                var i = root.indexOfMediaId(root.focusMediaId);
                root.focusMediaId = 0;
                viewerBridge.openIndex(i < 0 ? 0 : i);
            }
            return;
        }
        if (root.pendingOpenFile !== "" && appBridge && appBridge.mediaModel
                && !appBridge.mediaModel.loading
                && String(appBridge.mediaModel.folderPath || "") === folder) {
            var t = appBridge.mediaModel.indexOfPath(root.pendingOpenFile);
            if (t >= 0) {
                root.pendingOpenFile = "";
                root.focusMediaId = 0;
                root.pendingFolder = "";
                root.viewerFolder = folder;
                viewerBridge.openSequence([], appBridge.mediaModel.get(t).mediaId);
                root.setScreen("viewer");
                return;
            }
        }
        root.viewerFolder = folder;
        root.pendingFolder = folder;
        if (String(appBridge.mediaModel.folderPath) !== folder)
            appBridge.openFolder(folder, false);
        root.setScreen("viewer");
        root.tryOpenFirst();
    }

    function tryOpenFirst() {
        if (appBridge.mediaModel.loading) return;
        if (root.pendingOpenFile !== "") {
            var idx = appBridge.mediaModel.indexOfPath(root.pendingOpenFile);
            if (idx >= 0) {
                root.pendingOpenFile = "";
                root.pendingFolder = "";
                root.focusMediaId = 0;
                root.viewerFolder = appBridge.mediaModel.folderPath;
                viewerBridge.openSequence([], appBridge.mediaModel.get(idx).mediaId);
                root.setScreen("viewer");
                return;
            }
            if (!appBridge.mediaModel.loading) {
                root.pendingOpenFile = "";
                root.pendingFolder = "";
                root.focusMediaId = 0;
                appBridge.hint("目标文件不在当前目录，已返回工作区");
                if (root.screen === "viewer")
                    root.setScreen("canvas");
            }
            return;
        }
        if (root.pendingFolder === "")
            return;
        if (root.screen !== "viewer")
            return;
        if (appBridge.mediaModel.count <= 0)
            return;
        var index = 0;
        if (root.focusMediaId > 0) {
            index = root.indexOfMediaId(root.focusMediaId);
            root.focusMediaId = 0;
            if (index < 0)
                index = 0;
        }
        viewerBridge.openSequence([], appBridge.mediaModel.get(index).mediaId);
        root.pendingFolder = "";
    }

    function indexOfMediaId(mediaId) {
        if (!appBridge || !appBridge.mediaModel)
            return -1;
        return appBridge.mediaModel.indexOfMediaId(mediaId);
    }

    function refreshCanvas() {
        var rootPath = appBridge.canvasModel.rootPath;
        if (rootPath !== "")
            appBridge.startScan(rootPath);
    }

    function refreshAfterProcess() {
        var folder = appBridge.currentFolder;
        if (folder !== "") {
            // 三步各自兜底：任何一步失败都不能连累后面的刷新，
            // 也不能让调用方（closeReview）抛错后停在弹窗态。
            try {
                appBridge.mediaModel.setFolder("");
            } catch (e) {
                console.warn("refreshAfterProcess: 清空当前列表失败", e);
            }
            try {
                appBridge.openFolder(folder, true);
            } catch (e) {
                console.warn("refreshAfterProcess: 重载目录失败", e);
            }
        }
        try {
            root.refreshCanvas();
        } catch (e) {
            console.warn("refreshAfterProcess: 刷新目录树失败", e);
        }
    }

    // ---------------------------------------------------------------- 信号接线
    Connections {
        target: appBridge ? appBridge.mediaModel : null
        function onCountChanged() {
            root.tryOpenFirst();
        }
        function onLoadingChanged() {
            if (!appBridge.mediaModel.loading
                    && appBridge.mediaModel.count <= 0
                    && appBridge.mediaModel.folderPath === root.pendingFolder)
                root.pendingFolder = "";
        }
        function onFolderPathChanged() {
            if (root.screen === "viewer" && root.viewerFolder !== ""
                    && String(appBridge.mediaModel.folderPath || "") !== root.viewerFolder)
                root.setScreen("canvas");
        }
    }

    Connections {
        target: viewerBridge
        function onFeedback(message) {
            if (root.screen === "canvas") appBridge.hint(message);
        }
        function onFinishedChanged() {
            if (viewerBridge.finished && root.screen === "viewer") {
                if (appBridge && appBridge.mediaModel && appBridge.mediaModel.markedCount > 0) {
                    root.openReview("canvas");
                } else {
                    root.setScreen("canvas");
                }
            }
        }
        function onExitRequested() {
            if (root.screen === "viewer")
                viewerView.goBack();
        }
    }

    Connections {
        target: (typeof aiBridge !== "undefined") ? aiBridge : null
        function onFilesChanged() {
            root.refreshAfterProcess();
        }
    }

    Connections {
        target: appBridge
        function onHintShown(text) {
            hintToast.message = String(text || "");
            hintToast.seq = hintToast.seq + 1;
        }
        function onThemeChanged(name) {
            Tokens.themeName = name;
        }
        function onQualityChanged(value) {
            Tokens.qualityScale = value;
        }
        function onSystemDarkChanged(dark) {
            Tokens.systemDark = dark;
        }
        function onOpenFileRequested(filePath) {
            root.pendingOpenFile = String(filePath || "");
            root.tryOpenFirst();
        }
        function onWorkspaceEntered(path) {
            root.pendingFolder = "";
            root.pendingOpenFile = "";
            root.setScreen("canvas");
        }
        function onScreenAction(name) {
            if (name === "canvas_back") {
                if (root.settingsDialogOpen) {
                    root.closeSettings();
                    return;
                }
                if (dock.expanded) {
                    dock.expanded = false;
                    return;
                }
                if (workspaceView)
                    workspaceView.handleBack();
                return;
            }
            if (name === "settings_back") {
                if (root.settingsDialogOpen)
                    root.closeSettings();
                else
                    root.setScreen("canvas");
                return;
            }
            if (name === "review_prev" || name === "review_next")
                reviewDialog.stepPreview(name === "review_next" ? 1 : -1);
            if (name === "review_back") {
                if (reviewDialog.previewOpen) {
                    reviewDialog.closePreview();
                    return;
                }
                if (processBridge.waitingDecision) {
                    processBridge.cancel();
                    return;
                }
                if (!processBridge.processing && processBridge.stage === "idle"
                        && processBridge.confirmStep > 0) {
                    processBridge.confirmTo(processBridge.confirmStep - 1);
                    return;
                }
                reviewDialog.close();
            }
        }
    }

    Connections {
        target: settingsBridge
        function onAppearanceModeChanged(mode) {
            Tokens.appearanceMode = mode;
        }
        function onThemeChanged(name) {
            Tokens.themeName = name;
        }
    }

    // 设置独立弹窗
    SettingsDialog {
        id: settingsDialog
        anchors.fill: parent
        z: 50
        onClosed: root.settingsDialogOpen = false
    }

    // 核对清单弹窗
    ReviewDialog {
        id: reviewDialog
        anchors.fill: parent
        z: 50
        bridge: processBridge
        enabled: root.screen === "review"
        visible: root.screen === "review" || opacity > 0.01
        opacity: root.screen === "review" ? 1.0 : 0.0

        Behavior on opacity {
            NumberAnimation {
                duration: Tokens.durMed
                easing.type: Easing.BezierSpline
                easing.bezierCurve: Tokens.easeEmphasized
            }
        }

        onClosed: root.closeReview()
    }

    // 全局轻提示条
    ViewerToast {
        id: hintToast
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 48
        width: Math.max(160, hintToast.textWidth + Tokens.spaceL * 2)
        height: 38
        backdrop: null
        z: 60
    }

    Component.onCompleted: {
        Tokens.themeName = App ? App.theme : Tokens.themeName;
        Tokens.qualityScale = App ? App.qualityScale : Tokens.qualityScale;
        Tokens.systemDark = App ? App.systemDark : Tokens.systemDark;
        if (settingsBridge) {
            Tokens.lightTone = Qt.binding(() => settingsBridge.lightTone)
            Tokens.darkTone = Qt.binding(() => settingsBridge.darkTone)
            Tokens.appearanceMode = settingsBridge.appearanceMode;
        }
        applyScreen();
    }
}
