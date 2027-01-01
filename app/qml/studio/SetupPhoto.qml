import QtQuick
import glass

// This sample owns its flags. Never route a practice click to Studio.rate().
Rectangle {
    id: sample
    required property int step
    property int stars: 4
    property string flag: ""
    readonly property real inset: Math.round(width * .09)
    color: "#051b3b"
    clip: true

    function practice(action) {
        if (action.startsWith("star")) {
            const rating = Number(action.slice(4))
            stars = stars === rating ? 0 : rating
        } else {
            flag = action === "clear" || action === flag ? "" : action
        }
    }
    Connections {
        target: Studio
        function onSetupSample(action) { sample.practice(action) }
    }
    Item {
        id: scene
        anchors.fill: parent
        Image {
            anchors.fill: parent
            source: "Dawn.png"
            fillMode: Image.PreserveAspectCrop
            verticalAlignment: Image.AlignTop
            scale: sample.step === 2 ? 1.16 : 1
            Behavior on scale { NumberAnimation { duration: 650; easing.type: Easing.OutCubic } }
        }
        Rectangle {
            anchors.fill: parent
            gradient: Gradient {
                GradientStop { position: 0; color: "#46021a3c" }
                GradientStop { position: .28; color: "#00021a3c" }
                GradientStop { position: .53; color: "#00021a3c" }
                GradientStop { position: 1; color: "#f5031636" }
            }
        }
    }
    Row {
        x: sample.inset; y: Math.round(parent.height * .066); spacing: 12
        Rectangle {
            width: 36; height: 36; radius: 11; color: "#24ffffff"; border.color: "#66ffffff"
            Ico { anchors.centerIn: parent; width: 25; tint: "white"; icon: "image" }
        }
        Txt {
            text: ui.t("图片筛选器", "Photo Sorter"); color: "white"; height: 36
            font.pixelSize: 18; font.bold: true; font.letterSpacing: 1
        }
    }
    LiquidCapsule {
        id: glassBar
        objectName: "sampleGlass"
        backdrop: scene
        width: 328; height: 66
        x: Math.round((parent.width-width)/2)
        y: Math.round(parent.height * (sample.step === 2 ? .415 : .535) - height/2)
        Behavior on y { NumberAnimation { duration: 520; easing.type: Easing.OutCubic } }
        Rectangle {
            anchors.fill: parent; radius: height/2
            color: "transparent"; border.color: "#5fffffff"
        }
        Row {
            anchors.centerIn: parent; spacing: 2
            Repeater {
                model: 5
                Btn {
                    required property int index
                    objectName: "sampleStar"+index
                    width: 37; height: 40; radius: 18
                    capsule: glassBar
                    gold: sample.stars > index
                    tone: gold ? (ui.dark ? "#ffda76" : "#895009") : ui.ink
                    label: gold ? "★" : "☆"; px: 23
                    color: "transparent"
                    tip: (index+1)+" ★   ·   "+ui.o.keys["star"+(index+1)]
                    Accessible.name: tip
                    onHit: sample.practice("star"+(index+1))
                }
            }
            Item {
                width: 14; height: 40
                Rectangle { anchors.centerIn: parent; width: 1; height: 22; color: "#70ffffff" }
            }
            Repeater {
                model: ["pick", "reject"]
                Btn {
                    required property string modelData
                    capsule: glassBar
                    width: 41; height: 40; radius: 20; glyph: 22
                    icon: modelData === "pick" ? "checkmark" : "dismiss"
                    tone: active ? "white" : modelData === "pick" ? ui.success : ui.danger
                    active: sample.flag === modelData
                    solid: active
                    color: active ? (modelData === "pick" ? "#007652" : "#b82e41") : "transparent"
                    tip: ui.l(modelData)+"   ·   "+ui.o.keys[modelData]
                    onHit: sample.practice(modelData)
                }
            }
        }
    }
    Reveal { id: caption; enter: 470 }
    onStepChanged: caption.replay()
    Column {
        x: sample.inset; width: parent.width-2*x; spacing: 13
        anchors.bottom: parent.bottom; anchors.bottomMargin: parent.height*.092
        opacity: caption.value
        transform: Translate { y: 16*(1-caption.value) }
        Row {
            spacing: 9
            Rectangle { width: 24; height: 2; radius: 1; color: "#b3d8ff"; y: 8 }
            Txt {
                color: "#c2ddff"; font.pixelSize: 11; font.letterSpacing: 2; font.bold: true
                text: ["PHOTO SORTER", "WORKSPACE", "LIQUID GLASS", "CULLING", "VIEWER",
                       "MULTITHREADING", "WORKFLOW", "READY"][sample.step]
            }
        }
        Txt {
            width: parent.width; wrapMode: Text.Wrap; elide: Text.ElideNone
            font.pixelSize: Math.min(36, Math.round(sample.width*.057)); font.bold: true; color: "white"
            text: ui.t(["留住心动的那一帧", "从一个文件夹开始", "透过玻璃，看清细节", "先初选，再细看", "让操作顺手", "当前照片优先", "让原片留在原处", "准备好选片了"],
                       ["Find the frame you love", "Start with one folder", "Look through the glass", "Take a second look", "Make it feel familiar", "Your photo comes first", "Keep originals safe", "Ready to review"])[sample.step]
        }
        Txt {
            width: parent.width; wrapMode: Text.Wrap; elide: Text.ElideNone; lineHeight: 1.35
            font.pixelSize: sample.width > 500 ? 15 : 14; color: "#daeaff"
            text: [
                ui.t("试试上方的星级和入选按钮。这张样片上的操作不会写入你的图库。",
                     "Try the stars and flags above. Only the sample changes."),
                ui.t("每个工作区都有独立标签页。再次启动时，会回到上次打开的目录。",
                     "Each workspace opens in a tab. Return to your last folder on the next launch."),
                glassBar.useShader
                    ? ui.t("移动指针，观察边缘的折射与高光。拖动通透度滑块，看看山脊如何透过工具栏。",
                           "Hover over the glass to catch the reflections. Adjust clarity to see the ridge through the toolbar.")
                    : ui.t("当前使用软件渲染。拖动滑块可预览玻璃底色，硬件渲染还支持边缘折射。",
                           "Software rendering previews the tint. Hardware rendering also adds edge refraction."),
                ui.o.rounds ? ui.t("按 "+ui.o.keys.first+" 浏览未看过的照片，再按 "+ui.o.keys.second+" 集中复选待定照片。",
                                   "Use "+ui.o.keys.first+" for unseen shots and "+ui.o.keys.second+" to revisit undecided ones.")
                            : ui.t("打星、标记入选或排除，再按星级和状态筛选照片。","Rate and flag images, then filter by rating and status."),
                ui.t("现在就按 "+ui.o.keys.pick+" 入选，按 "+ui.o.keys.reject+" 排除，或按 "+ui.o.keys.clear+" 清除样片标记。",
                     "Try "+ui.o.keys.pick+" to pick, "+ui.o.keys.reject+" to reject or "+ui.o.keys.clear+" to clear the flag."),
                ui.t("多线程引擎先处理正在查看的照片和屏幕内的缩略图，再预加载相邻图片、读取拍摄信息。",
                     "The engine prioritizes your current photo and visible thumbnails over prefetching and metadata."),
                ui.t("排除只会添加标记。按 "+ui.o.keys.review+" 打开清单，核对后再决定是否处理文件。",
                     "Rejecting only adds a flag. Use "+ui.o.keys.review+" to review files before cleanup."),
                ui.t("按 "+ui.o.keys.palette+" 搜索命令，按 "+ui.o.keys.settings+" 随时调整偏好或重新运行引导。",
                     "Use "+ui.o.keys.palette+" for commands or "+ui.o.keys.settings+" for settings and this tour.")
            ][sample.step]
        }
    }
}
