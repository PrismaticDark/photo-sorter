import QtQuick
import QtQuick.Effects
import glass

/*
 * 玻璃基元（克制版）。
 *
 * 视觉构成：
 *   1. 柔和投影（SoftShadow 着色器，只画在本体外侧，不压暗半透明本体）
 *   2. 背景实时模糊（ShaderEffectSource 抓背景 + fragment shader 内建多点模糊）
 *   3. 一圈 1px hairline 描边（由玻璃着色器按圆角 SDF 画，只有一条，不重复）
 *
 * 相比旧版的改动：
 *   * 去掉折射、色散、指针镜面高光、按压凹陷 —— 只保留「模糊 + 染色 + 描边」；
 *   * 阴影从「纯色圆角矩形外扩」（其实是硬边灰环）换成真正的柔光；
 *   * 去掉与着色器描边重复的 1px Rectangle 边框；
 *   * 新增 surfaceFill：不传 backdrop 时直接用实心 surface 色（更接近 Apple 的卡片）。
 *
 * 性能与正确性约定：
 *   - backdrop 必须是「只含背景内容的独立 item」，不要传 parent；
 *   - **只抓取玻璃背后那一块区域**：ShaderEffectSource.sourceRect = backdropArea，
 *     纹理 UV 与玻璃区域一一对应，着色器直接用 uv 采样，
 *     不再出现「整张背景缩放后再裁剪」导致的错位；
 *   - ShaderEffectSource 必须 visible: true，Qt 不渲染不可见的 source；
 *   - blurEnabled = false 时不采样背景，退化为纯色卡片。
 */
Item {
    id: root

    // ------------------------------------------------------------------
    // 公开 API
    // ------------------------------------------------------------------
    property real radius: Tokens.radiusL
    property Item backdrop: null
    property bool backdropLive: true
    property bool blurEnabled: backdrop !== null
    // 屏幕空间的视觉模糊半径（px）
    property real blurRadius: Tokens.blurMax
    // 模糊纹理相对玻璃尺寸的缩小倍数
    property real blurDownsample: Tokens.blurDownsample

    property color tintColor: Tokens.glassTint
    property real tintStrength: Tokens.tintStrength
    // 不模糊时的实心底色
    property color flatColor: Tokens.surface
    property real rimIntensity: Tokens.rimIntensity
    // 描边颜色（可被外部覆盖）
    property color rimColor: Tokens.separatorStrong
    // 阴影颜色（可被外部覆盖）
    property color shadowColor: Tokens.shadow
    property real specIntensity: Tokens.specIntensity
    property real refract: 0.0

    property real elevation: Tokens.elevation
    property bool showShadow: elevation > 0

    // 0..1，按下 / 悬停程度（保留给按钮的微动效）
    property real pressAmount: 0
    property real hoverAmount: 0
    property bool trackPointer: true

    default property alias content: contentHolder.data

    implicitWidth: 240
    implicitHeight: 120

    readonly property bool chainActive: blurEnabled && backdrop !== null
    readonly property real ds: Math.max(1, blurDownsample)

    // ------------------------------------------------------------------
    // 几何同步（玻璃在 backdrop 坐标系里的矩形）
    // ------------------------------------------------------------------
    // backdropArea 是玻璃在 backdrop 坐标系中的矩形（backdrop 原生像素），
    // 直接用作 ShaderEffectSource.sourceRect —— 先裁剪、再采样，
    // 玻璃里映出的背景才会与它真正压住的那一块对齐。
    property rect backdropArea: Qt.rect(0, 0, 1, 1)

    function _syncBackdropArea() {
        if (!backdrop || backdrop.width <= 0 || backdrop.height <= 0) {
            backdropArea = Qt.rect(0, 0, 1, 1);
            return;
        }
        var tl = root.mapToItem(backdrop, Qt.point(0, 0));
        var br = root.mapToItem(backdrop, Qt.point(root.width, root.height));
        var x = Math.min(tl.x, br.x);
        var y = Math.min(tl.y, br.y);
        var w = Math.abs(br.x - tl.x);
        var h = Math.abs(br.y - tl.y);
        // 夹到 backdrop 范围内，避免采样越界
        x = Math.max(0, Math.min(x, backdrop.width - 1));
        y = Math.max(0, Math.min(y, backdrop.height - 1));
        w = Math.max(1, Math.min(w, backdrop.width - x));
        h = Math.max(1, Math.min(h, backdrop.height - y));
        backdropArea = Qt.rect(x, y, w, h);
    }
    onXChanged: _syncBackdropArea()
    onYChanged: _syncBackdropArea()
    onWidthChanged: _syncBackdropArea()
    onHeightChanged: _syncBackdropArea()
    onBackdropChanged: _syncBackdropArea()
    Component.onCompleted: _syncBackdropArea()

    // 玻璃可能位于被缩放 / 平移的父级里（例如无限画布上的照片墙），
    // 父级变换变化时 x/y 不变，但玻璃在 backdrop 里的位置变了。
    // 用一个低频定时器持续同步，保证背景采样不会错位。
    Timer {
        id: areaSyncTimer
        interval: 250
        repeat: true
        running: root.chainActive && root.visible
        onTriggered: root._syncBackdropArea()
    }

    Behavior on pressAmount {
        NumberAnimation {
            duration: Tokens.durFast
            easing.type: Easing.BezierSpline
            easing.bezierCurve: Tokens.easeOut
        }
    }
    Behavior on hoverAmount {
        NumberAnimation {
            duration: Tokens.durFast
            easing.type: Easing.BezierSpline
            easing.bezierCurve: Tokens.easeOut
        }
    }

    // ------------------------------------------------------------------
    // 1. 柔和投影
    //
    // 旧版是「一圈纯色圆角矩形向外扩 elevation*0.5」——那不是阴影，
    // 而是一圈硬边的灰环（圆形按钮上尤其明显，看着像描边又像脏边）。
    // 现在用 SoftShadow 着色器画真正的柔光，且**只画在本体外侧**，
    // 不会把半透明玻璃本体压暗。
    // ------------------------------------------------------------------
    ShaderEffect {
        id: shadowFx
        anchors.fill: parent
        anchors.margins: -Math.max(2, root.elevation * 2)
        visible: root.showShadow

        fragmentShader: "shaders/SoftShadow.frag.qsb"

        // 属性顺序必须与 .frag 里 uniform block 的成员顺序一致
        property vector2d size: Qt.vector2d(shadowFx.width, shadowFx.height)
        property vector2d boxSize: Qt.vector2d(root.width, root.height)
        property real radius: root.radius
        property color shadowColor: root.shadowColor
        property real blur: Math.max(2, root.elevation * 1.6)
        property real offsetY: Math.max(1, root.elevation * 0.35)

        onStatusChanged: if (status === ShaderEffect.Error) console.warn("[GlassSurface] shadow shader error:", log)
    }

    // ------------------------------------------------------------------
    // 2. 背景模糊链
    // ------------------------------------------------------------------
    ShaderEffectSource {
        id: bgSource
        x: 0
        y: 0
        width: root.width
        height: root.height
        visible: true
        sourceItem: root.backdrop
        live: root.backdropLive && root.visible
        hideSource: false
        // 只抓玻璃背后这一块：纹理 UV 与玻璃区域一一对应
        sourceRect: root.backdropArea
        textureSize: Qt.size(
            Math.max(1, Math.round(root.backdropArea.width / root.ds)),
            Math.max(1, Math.round(root.backdropArea.height / root.ds)))
    }

    // 无模糊时的纯色源，保证 shader 始终有合法的纹理输入。
    // 不能用 visible: false / opacity: 0 —— Qt 不渲染这类项。
    Rectangle {
        id: flatSource
        width: 2
        height: 2
        color: "transparent"
        visible: true
    }

    // ------------------------------------------------------------------
    // 3. 玻璃本体（无模糊时直接走原生 Rectangle，兼顾性能与软件渲染一致性）
    // ------------------------------------------------------------------
    Rectangle {
        id: flatCard
        anchors.fill: parent
        radius: root.radius
        color: root.flatColor
        border.width: root.rimIntensity > 0 ? 1 : 0
        border.color: root.rimColor
        visible: !root.chainActive
    }

    ShaderEffect {
        id: glass
        anchors.fill: parent
        visible: root.chainActive

        fragmentShader: "shaders/GlassSurface.frag.qsb"

        // 属性顺序必须与 .frag 里 uniform block 的成员顺序一致
        property var source: root.chainActive ? bgSource : flatSource

        property vector2d size: Qt.vector2d(root.width, root.height)
        property real radius: root.radius
        property color tintColor: root.tintColor
        property real tintStrength: root.tintStrength
        property color rimColor: root.rimColor
        property real rimIntensity: root.rimIntensity
        property real specIntensity: root.specIntensity
        property real refract: root.refract
        property vector2d pointer: Qt.vector2d(0.5, 0.12)
        property real press: root.pressAmount
        property real hover: root.hoverAmount
        property color flatColor: root.flatColor
        property real useSource: root.chainActive ? 1 : 0

        property vector2d blurRadiusUv: Qt.vector2d(
            root.blurRadius * 0.55 / Math.max(root.width, 1),
            root.blurRadius * 0.55 / Math.max(root.height, 1))
        property int blurTaps: Tokens.qualityScale >= 0.85 ? 2 : 1

        onStatusChanged: if (status === ShaderEffect.Error) console.warn("[GlassSurface] shader error:", log)
    }

    // ------------------------------------------------------------------
    // 4. hairline 描边
    //
    // 描边由玻璃着色器按圆角 SDF 画（见 GlassSurface.frag 的 band），
    // 这里**不再**叠一个 1px 的 Rectangle —— 旧版两者同时存在，
    // 圆形按钮上会出现「一圈灰环 + 一条细线」的双重描边。
    // ------------------------------------------------------------------

    // ------------------------------------------------------------------
    // 内容
    // ------------------------------------------------------------------
    Item {
        id: contentHolder
        anchors.fill: parent
    }

    // ------------------------------------------------------------------
    // 悬停
    // ------------------------------------------------------------------
    HoverHandler {
        id: hover
        enabled: root.trackPointer
        onHoveredChanged: root.hoverAmount = hovered ? 1 : 0
    }
}
