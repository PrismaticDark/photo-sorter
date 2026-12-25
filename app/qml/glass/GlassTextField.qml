import QtQuick
import glass

/*
 * GlassTextField —— Apple 风格输入框（内嵌 TextInput，不用 TextField 控件）。
 *
 * 下沉底 + 1px 描边；聚焦时描边换成强调色，并浮出一圈柔和外发光。
 */
Item {
    id: root

    // ------------------------------------------------------------------
    // 公开 API
    // ------------------------------------------------------------------
    property string text: ""
    // 内部输入副本：外部 text 只由绑定驱动，用户输入通过 textEdited 上报
    property string _inner: ""
    property string placeholder: ""
    property bool password: false
    property bool readOnly: false
    property int maximumLength: 32767
    property Item backdrop: null
    // 当前输入框里的真实内容（text 是"外部数据源驱动的只读绑定"，
    // 用户敲进去的东西要走 textEdited 上报，不能直接读 text）
    readonly property string value: input.text

    signal accepted()
    signal editingFinished()
    // 用户输入上报：外部据此更新数据源（text 本身只由绑定驱动）
    signal textEdited(string value)

    // 直接写入并按"用户输入"上报。
    // 用途：粘贴按钮、外部程序写入、以及自动化测试（回归"输入存不下来"这类问题）。
    function setValue(t) {
        var v = String((t === undefined || t === null) ? "" : t);
        input.text = v;
        root._inner = v;
        root.textEdited(v);
    }

    // ------------------------------------------------------------------
    // 尺寸
    // ------------------------------------------------------------------
    implicitWidth: 200
    implicitHeight: 30

    readonly property bool focused: input.activeFocus

    opacity: enabled ? 1 : 0.4

    // ------------------------------------------------------------------
    // 外发光（聚焦时浮出）
    // ------------------------------------------------------------------
    Rectangle {
        anchors.fill: parent
        anchors.margins: -3
        radius: Tokens.radiusM + 3
        color: "transparent"
        border.width: 3
        border.color: Tokens.accent
        opacity: root.focused ? 0.14 : 0
        Behavior on opacity {
            NumberAnimation { duration: Tokens.durFast; easing.type: Easing.OutCubic }
        }
    }

    // ------------------------------------------------------------------
    // 输入区
    // ------------------------------------------------------------------
    Rectangle {
        id: box
        anchors.fill: parent
        radius: Tokens.radiusS
        color: Tokens.surfaceSunken
        border.width: 1
        border.color: root.focused ? Tokens.accent : Tokens.separator
        Behavior on border.color {
            ColorAnimation { duration: Tokens.durFast; easing.type: Easing.OutCubic }
        }

        TextInput {
            id: input
            anchors.fill: parent
            leftPadding: 10
            rightPadding: 10
            topPadding: 4
            bottomPadding: 4
            clip: true
            verticalAlignment: TextInput.AlignVCenter
            selectByMouse: true
            selectionColor: Tokens.accent
            selectedTextColor: Tokens.accentText
            readOnly: root.readOnly
            maximumLength: root.maximumLength
            echoMode: root.password ? TextInput.Password : TextInput.Normal
            font.family: Tokens.fontFamily
            font.pixelSize: Tokens.fontBody
            color: Tokens.textPrimary

            onTextEdited: {
                root._inner = text
                root.textEdited(text)
            }
            onAccepted: root.accepted()
            onEditingFinished: root.editingFinished()
        }
    }

    // ------------------------------------------------------------------
    // placeholder
    // ------------------------------------------------------------------
    Text {
        anchors.left: parent.left
        anchors.leftMargin: 10
        anchors.right: parent.right
        anchors.rightMargin: 10
        anchors.verticalCenter: parent.verticalCenter
        text: root.placeholder
        visible: root.placeholder !== "" && input.text === "" && !input.activeFocus
        font.family: Tokens.fontFamily
        font.pixelSize: Tokens.fontBody
        color: Tokens.textTertiary
    }

    // ------------------------------------------------------------------
    // 焦点同步
    // ------------------------------------------------------------------
    onTextChanged: {
        if (input.text !== root.text) {
            root._inner = root.text
            input.text = root.text
        }
    }
    TapHandler {
        enabled: root.enabled
        onTapped: input.forceActiveFocus()
    }
    Component.onCompleted: {
        root._inner = root.text
        input.text = root.text
    }
}
