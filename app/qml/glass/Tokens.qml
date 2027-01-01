pragma Singleton
import QtQuick

/*
 * 设计令牌 —— 全局唯一的视觉来源。
 *
 * 设计语言（Apple 风 / 简约）：
 *   * 中性灰阶打底，只保留一个强调色；主题之间只换强调色与极轻的背景色相偏；
 *   * 用「分隔线 + 层次底色」表达层级，不用重阴影、不用彩色渐变；
 *   * 圆角统一、留白充足、动效短促克制（140~320ms）。
 *
 * 浅色 / 深色：
 *   appearanceMode = "system" 时跟随系统（由 Python 侧写入 systemDark），
 *   也可强制 "light" / "dark"。
 */
QtObject {
    id: t
    function liquidHost(item) {
        for (let node = item.parent; node; node = node.parent)
            if ("liquidTexture" in node) return node
        return null
    }
    // mapToItem does not create binding dependencies. Track the Scale and
    // Translate objects too, including rows sliding inside a glass control.
    function liquidRect(subject, target, ancestor) {
        for (const start of [subject, target]) {
            for (let node = start; node && node !== ancestor; node = node.parent) {
                void (node.x, node.y, node.width, node.height, node.scale, node.rotation)
                for (const tr of node.transform) {
                    if ("xScale" in tr) void (tr.xScale, tr.yScale, tr.origin)
                    if ("x" in tr) void (tr.x, tr.y)
                }
            }
        }
        return subject.mapToItem(target, 0, 0, subject.width, subject.height)
    }

    // =====================================================================
    // 主题（8 套，克制配色）
    // =====================================================================

    readonly property var themes: ({
        "blueWhite": {
            name: "蓝白", group: "清爽",
            accent: "#0A7CFF",
            lightBg: "#F3F6FB", darkBg: "#14171C"
        },
        "orangeWhite": {
            name: "橙白", group: "暖调",
            accent: "#D9762B",
            lightBg: "#FBF5F0", darkBg: "#1A1614"
        },
        "mintFresh": {
            name: "薄荷清新", group: "清新",
            accent: "#1E9A62",
            lightBg: "#F1F8F4", darkBg: "#141A17"
        },
        "sakura": {
            name: "樱粉", group: "暖调",
            accent: "#D64876",
            lightBg: "#FBF2F5", darkBg: "#1A1518"
        },
        "warmSand": {
            name: "暖沙", group: "暖调",
            accent: "#93724A",
            lightBg: "#F9F6F0", darkBg: "#1A1815"
        },
        "violet": {
            name: "紫罗兰", group: "清爽",
            accent: "#6054C7",
            lightBg: "#F5F3FB", darkBg: "#17161E"
        },
        "darkMidnight": {
            name: "午夜深蓝", group: "深色",
            accent: "#4C8DFF",
            lightBg: "#EEF2F8", darkBg: "#0F1218"
        },
        "graphite": {
            name: "石墨灰", group: "深色",
            accent: "#78808C",
            lightBg: "#F5F5F6", darkBg: "#191A1C"
        }
    })

    // 主题清单的权威来源是 Python 侧（settingsBridge.themeList），
    // 这里不再维护第二份，避免改一处漏一处。

    // =====================================================================
    // 当前外观状态
    // =====================================================================

    property string themeName: "blueWhite"
    // "system" | "light" | "dark"
    property string appearanceMode: "system"
    // 系统当前是否为深色（由 Python 侧写入）
    property bool systemDark: false

    readonly property var theme: (themes[themeName] !== undefined)
        ? themes[themeName] : themes["blueWhite"]

    readonly property bool dark:
        appearanceMode === "dark" || (appearanceMode === "system" && systemDark)

    readonly property string accentHex: theme.accent

    // =====================================================================
    // 中性色阶
    // =====================================================================

    // 页面底色（随主题微偏）
    property real lightTone: 50
    property real darkTone: 50
    property real glassClarity: 82
    function shade(base, isDark) {
        const v = isDark ? darkTone : lightTone
        const alpha = Math.abs(v-50) / 50
        return Qt.tint(base, v < 50 ? Qt.rgba(0,0,0,alpha*(isDark ? .52 : .13))
                                    : Qt.rgba(1,1,1,alpha*(isDark ? .15 : .65)))
    }
    readonly property color bg: shade(dark ? theme.darkBg : theme.lightBg, dark)
    // 卡片 / 面板
    readonly property color surface: shade(dark ? "#1E1F22" : "#FFFFFF", dark)
    // 次级填充（列表分组、表头）
    readonly property color surfaceAlt: shade(dark ? "#26272B" : "#FAFAFC", dark)
    // 下沉层（输入框底、轨道）
    readonly property color surfaceSunken: shade(dark ? "#141517" : "#EFEFF2", dark)

    readonly property color textPrimary: dark ? "#F2F2F5" : "#1C1C1E"
    readonly property color textSecondary: dark ? "#9A9AA0" : "#6B6B70"
    readonly property color textTertiary: dark ? "#707076" : "#94949A"
    // 强调色上的文字（浅色主题用白，深色主题用近黑）
    readonly property color accentText: dark ? "#0B0B0D" : "#FFFFFF"

    readonly property color accent: accentHex
    // 强调色的低强度版本（选中背景、标签底）
    readonly property color accentSoft: Qt.rgba(accent.r, accent.g, accent.b, dark ? 0.20 : 0.12)

    readonly property color separator: dark
        ? Qt.rgba(1, 1, 1, 0.10) : Qt.rgba(0, 0, 0, 0.085)
    readonly property color separatorStrong: dark
        ? Qt.rgba(1, 1, 1, 0.18) : Qt.rgba(0, 0, 0, 0.14)
    // 控件的默认底色
    readonly property color fill: dark
        ? Qt.rgba(1, 1, 1, 0.07) : Qt.rgba(0, 0, 0, 0.045)
    readonly property color fillHover: dark
        ? Qt.rgba(1, 1, 1, 0.11) : Qt.rgba(0, 0, 0, 0.075)
    // 阴影（自带 alpha，调用方不要再乘透明度）
    readonly property color shadow: dark
        ? Qt.rgba(0, 0, 0, 0.50) : Qt.rgba(0, 0, 0, 0.14)

    readonly property color danger: dark ? "#FF6961" : "#D9342B"
    readonly property color dangerSoft: dark
        ? Qt.rgba(1, 0.41, 0.38, 0.18) : Qt.rgba(0.85, 0.20, 0.17, 0.10)
    readonly property color success: dark ? "#3DD68C" : "#1E8E4E"
    readonly property color successSoft: dark
        ? Qt.rgba(0.24, 0.84, 0.55, 0.18) : Qt.rgba(0.12, 0.56, 0.31, 0.10)
    readonly property color warning: dark ? "#FFB340" : "#B7791F"
    readonly property color warningSoft: dark
        ? Qt.rgba(1, 0.70, 0.25, 0.18) : Qt.rgba(0.72, 0.47, 0.12, 0.10)

    // 玻璃（侧边栏 / 浮层）用的半透明底
    readonly property color glassTint: dark
        ? Qt.rgba(0.10, 0.10, 0.11, 0.72) : Qt.rgba(1, 1, 1, 0.72)
    // 玻璃染色强度（越大越接近实心表面色）
    readonly property real tintStrength: dark ? 0.30 : 0.72

    // =====================================================================
    // 形状
    // =====================================================================

    readonly property real radiusXS: 4
    readonly property real radiusS: 6
    readonly property real radiusM: 10
    readonly property real radiusL: 14
    readonly property real radiusXL: 18
    readonly property real radiusPill: 999

    readonly property real spaceXS: 4
    readonly property real spaceS: 8
    readonly property real spaceM: 12
    readonly property real spaceL: 16
    readonly property real spaceXL: 24
    readonly property real spaceXXL: 32

    // 侧边栏宽度
    readonly property real sidebarWidth: 232
    // 顶部标题栏高度
    readonly property real toolbarHeight: 52

    // =====================================================================
    // 字体
    // =====================================================================

    readonly property string fontFamily: _firstAvailable(
        ["Microsoft YaHei UI", "PingFang SC", "Noto Sans CJK SC", "Segoe UI Variable Text", "Segoe UI"])
    readonly property string fontMono: _firstAvailable(
        ["Cascadia Mono", "Cascadia Code", "Consolas", "DejaVu Sans Mono"])

    // 从候选列表里挑第一个系统里真正装了的字体；
    // 都装不上时退回列表第一个（Qt 会自己做最后兜底），避免出现方框字。
    function _firstAvailable(candidates) {
        var available = [];
        // 1) 走 Python 侧 QFontDatabase（最可靠）
        try {
            if (typeof App !== "undefined" && App && App.fontFamilies) {
                var fams = App.fontFamilies();
                if (fams && fams.length !== undefined) {
                    for (var i = 0; i < fams.length; i++)
                        available.push(fams[i]);
                }
            }
        } catch (e) {
            available = [];
        }
        // 2) 退而求其次：Qt 6 的 Qt.fontFamilies()
        if (available.length === 0) {
            try {
                if (Qt.fontFamilies) {
                    var fams2 = Qt.fontFamilies();
                    if (fams2 && fams2.length !== undefined) {
                        for (var k = 0; k < fams2.length; k++)
                            available.push(fams2[k]);
                    }
                }
            } catch (e2) {
                available = [];
            }
        }
        // 3) 只剩当前 app 字体时，至少确认它本身可用
        if (available.length === 0 && Qt.application.font && Qt.application.font.family)
            available.push(Qt.application.font.family);
        for (var j = 0; j < candidates.length; j++) {
            if (available.indexOf(candidates[j]) >= 0)
                return candidates[j];
        }
        return candidates.length > 0 ? candidates[0] : "";
    }

    readonly property int fontCaption: 10
    readonly property int fontFootnote: 11
    readonly property int fontSubhead: 12
    readonly property int fontBody: 13
    readonly property int fontCallout: 15
    readonly property int fontHeadline: 17
    readonly property int fontTitle: 22
    readonly property int fontTitle2: 28

    // =====================================================================
    // 动效（短促克制）
    // =====================================================================

    readonly property int durPress: 90
    readonly property int durFast: 140
    readonly property int durExit: 150
    readonly property int durMed: 220
    readonly property int durEnter: 260
    readonly property int durSlow: 320
    readonly property int durPage: 280
    readonly property int durReveal: 360

    // 注意：Qt（6.12）的 Easing.BezierSpline 曲线格式是 spline 段列表：
    // [c1x, c1y, c2x, c2y, endx, endy] —— 单段三次贝塞尔终点固定为 (1, 1)，
    // 所以每个曲线必须写 6 个值。只写 4 个值会被 Qt 静默丢弃，退化成线性，
    // 看起来就是「僵硬、不优雅」。
    readonly property var easeOut: [0.25, 0.10, 0.25, 1.0, 1.0, 1.0]
    readonly property var easeInOut: [0.45, 0.00, 0.55, 1.0, 1.0, 1.0]
    readonly property var easeEmphasized: [0.32, 0.72, 0.00, 1.0, 1.0, 1.0]
    readonly property var easeBack: [0.34, 1.30, 0.64, 1.0, 1.0, 1.0]
    // 入场 / 落位：起步干脆、尾巴柔和收住（快起慢停，quint-out）
    readonly property var easeSettle: [0.22, 1.00, 0.36, 1.00, 1.0, 1.0]
    // 离场：加速离开，不拖泥带水
    readonly property var easeExit: [0.40, 0.00, 1.00, 1.00, 1.0, 1.0]
    // 柔和起落：用于下坠、推入等有方向的位移
    readonly property var easeGlide: [0.40, 0.00, 0.60, 1.00, 1.0, 1.0]

    // 把数值限制在 0..1（QML 绑定里做曲线插值时用）
    function unit(v) {
        var n = Number(v);
        if (isNaN(n) || n <= 0) return 0;
        if (n >= 1) return 1;
        return n;
    }

    // =====================================================================
    // 玻璃材质参数（克制：轻模糊、无折射）
    // =====================================================================

    readonly property real blurMax: 20
    readonly property real blurDownsample: 2.0
    // 描边强度：1.0 = 按 rimColor 自身的 alpha 画一圈清晰的 hairline。
    // （旧值 0.30 配合旧着色器的「整面染色」bug，等于几乎看不出描边。）
    readonly property real rimIntensity: 1.0
    readonly property real specIntensity: 0.08
    readonly property real elevation: 8

    // 0..1，由性能监测器实时写入；压力越大越低，玻璃自动变"轻"。
    property real qualityScale: 1.0

    // =====================================================================
    // 摄影工具语义色（固定语义，不随主题更换；深色下提明度保对比）
    // =====================================================================

    // RAW / 视频 / 收藏 三类媒体与标记
    readonly property color rawCyan: dark ? "#45C4D8" : "#1798AE"
    readonly property color videoViolet: dark ? "#A79BFF" : "#7A68E8"
    readonly property color markAmber: dark ? "#F0B45A" : "#C9821E"
    // 聚焦环 / 遮罩 / 浮层底
    readonly property color focusRing: dark ? Qt.rgba(1, 1, 1, 0.42) : Qt.rgba(0, 0, 0, 0.26)
    readonly property color scrim: dark ? Qt.rgba(0, 0, 0, 0.62) : Qt.rgba(18, 20, 24, 0.30)
    readonly property color overlaySurface: dark ? "#1C1E22" : "#FFFFFF"
    // 抬升面（浮层 / 弹出层）与更强的描边
    readonly property color surfaceRaised: dark ? "#26282D" : "#FFFFFF"
    readonly property color borderStrong: dark ? Qt.rgba(1, 1, 1, 0.20) : Qt.rgba(0, 0, 0, 0.16)
    readonly property color textInverse: dark ? "#101214" : "#FFFFFF"

    // =====================================================================
    // 字阶别名（semantic；数值与旧 token 对齐，便于逐页迁移）
    // =====================================================================

    readonly property int fontMicro: fontCaption
    readonly property int fontData: fontFootnote
    readonly property int fontLabel: fontSubhead
    readonly property int fontTitle3: 18

    // =====================================================================
    // 圆角档（收敛层级：2 / 3 / 5 / 8 / 全圆）
    // =====================================================================

    readonly property real radius2: 2
    readonly property real radius3: 3
    readonly property real radius5: 5

    // =====================================================================
    // 控件与图标尺寸（高密度桌面）
    // =====================================================================

    readonly property real controlSM: 26
    readonly property real controlMD: 30
    readonly property real controlLG: 34
    readonly property real rowHeight: 32
    readonly property real iconSM: 14
    readonly property real iconMD: 18
    readonly property real iconLG: 22
    readonly property int durInstant: 90

    function q(value) { return value * qualityScale }
}
