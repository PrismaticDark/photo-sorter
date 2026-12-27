import QtQuick
import QtQuick.Controls
import "Words.js" as Words
Item {
    id: prefs
    property var pages:["general","library","viewer","info","shortcuts","filters","editor","storage","about"]
    property string expanded:""
    property int page:ui.page
    onPageChanged:{scroll.contentY=0;Studio.bind("")}
    component Heading: Txt {height:30;color:ui.muted;font.pixelSize:12;font.bold:true;x:11}
    component Block: Rectangle {
        width:scroll.width;height:50;radius:12;color:ui.tile
    }
    component Toggle: Rectangle {
        property bool value
        signal hit()
        width:40;height:24;radius:12;color:value?"#2bc94a":ui.dark?"#505058":"#d3d4da"
        Rectangle {x:parent.value?18:2;Behavior on x{NumberAnimation{duration:220;easing.type:Easing.OutBack}} y:2;width:20;height:20;radius:10;color:"white";border.color:"#16000000"}
        MouseArea {anchors.fill:parent;onClicked:parent.hit()}
    }
    component Choice: Rectangle {
        property string field
        property var values:[]
        property var numbers:[]
        width:choices.width+4;height:30;radius:10;color:ui.dark?"#38383f":"#dcdde5"
        Row {
            id:choices;x:2;y:1
            Repeater {
                model:parent.parent.values
                Btn {
                    required property int index
                    required property string modelData
                    property var val:choices.parent.numbers.length?choices.parent.numbers[index]:index
                    label:modelData;px:12;height:28;bold:ui.o[choices.parent.field]===val
                    color:bold?ui.panel:"transparent";tone:bold?ui.ink:ui.muted
                    onHit:ui.opt(choices.parent.field,val)
                }
            }
        }
    }
    component Option: Block {
        id:opt
        property string field
        property string label:ui.l(field)
        property string desc
        property var values:[]
        property var numbers:[]
        height:desc?76:50
        Column {
            x:14;anchors.verticalCenter:parent.verticalCenter;width:parent.width-(opt.values.length?choice.width:40)-42;spacing:4
            Txt {width:parent.width;text:opt.label}
            Txt {visible:!!opt.desc;width:parent.width;text:opt.desc;color:ui.muted;font.pixelSize:11;wrapMode:Text.Wrap}
        }
        Toggle {visible:!opt.values.length;anchors.right:parent.right;anchors.rightMargin:14;anchors.verticalCenter:parent.verticalCenter;value:!!ui.o[opt.field];onHit:ui.toggle(opt.field)}
        Choice {id:choice;visible:opt.values.length>0;anchors.right:parent.right;anchors.rightMargin:14;anchors.verticalCenter:parent.verticalCenter;values:opt.values;numbers:opt.numbers;field:opt.field}
    }
    Txt {x:18;y:17;text:ui.l("settings");font.bold:true;font.pixelSize:17}
    Column {
        x:11;y:56;spacing:3
        Repeater {
            model:prefs.pages
            Item {
                required property int index
                required property string modelData
                width:169;height:index===5||index===7?45:34
                Rectangle {
                    anchors.bottom:parent.bottom;width:169;height:34;radius:8;color:index===prefs.page?ui.solidBlue:area.containsMouse?ui.tile:"transparent"
                    Rectangle {
                        x:9;y:6;width:22;height:22;radius:6
                        color:["#3493ff","#05a58e","#6f66d9","#1dbd67","#ad4cc8","#ff8323","#fb6559","#399bd4","#85858d"][index]
                        Ico {anchors.centerIn:parent;icon:["settings","grid","image","panel","list","filter","arrowupload","folder","info"][index];width:13;tint:"white"}
                    }
                    Txt {x:39;height:34;text:ui.l(modelData);font.bold:index===prefs.page;color:index===prefs.page?"white":ui.ink}
                    MouseArea {id:area;anchors.fill:parent;hoverEnabled:true;onClicked:ui.page=index}
                }
            }
        }
    }
    Btn {
        anchors.left:parent.left;anchors.bottom:parent.bottom;anchors.leftMargin:11;anchors.bottomMargin:11
        width:169;label:ui.l("advanced");tone:ui.blue
        tip:ui.t("画质模式、原图/缓存、大文件阈值等高级选项","Quality mode, original decoding, cache and large-file threshold")
        onHit:ui.run("advanced")
    }
    Rectangle {x:190;width:1;height:parent.height;color:ui.line}
    Txt {x:212;y:16;text:ui.l(pages[page]);font.bold:true;font.pixelSize:15}
    Btn {anchors.right:parent.right;anchors.rightMargin:16;y:13;width:28;height:28;chip:true;color:ui.tile;icon:"dismiss";glyph:13;onHit:ui.leaveOverlay()}
    Rectangle {x:191;y:52;width:parent.width-x;height:1;color:ui.line}
    Flickable {
        id:scroll;x:213;y:63;width:parent.width-x-22;height:parent.height-y-12;clip:true
        contentHeight:content.height+20;boundsBehavior:Flickable.StopAtBounds
        ScrollBar.vertical:ScrollBar{}
        Column {
            id:content;width:parent.width;spacing:3
            Column {
                visible:prefs.page===0;spacing:2
                Heading{text:ui.t("外观","Appearance")}
                Block {
                    height:120
                    Row {
                        x:4;y:4
                        Repeater {
                            model:ui.t(["自动","浅色","深色"],["System","Light","Dark"])
                            Rectangle {
                                required property int index
                                required property string modelData
                                width:(scroll.width-8)/3;height:112;radius:8;color:ui.o.theme===index?ui.panel:"transparent";border.color:ui.o.theme===index?ui.line:"transparent"
                                Rectangle {
                                    y:10;anchors.horizontalCenter:parent.horizontalCenter;width:112;height:68;radius:5;color:index===2?"#3d4249":"#d8dce1"
                                    Rectangle {x:21;y:10;width:91;height:58;color:index===2?"#1c1d23":"#fafafa"}
                                    Rectangle {visible:index===0;x:56;width:56;height:68;color:"#202128"}
                                    Row {
                                        x:26;y:19;spacing:4
                                        Repeater {
                                            model:["#a5d5e3","#ecbb69","#c7c2f4"]
                                            Rectangle {required property int index;required property string modelData;width:24;height:40;radius:2;color:modelData;clip:true
                                                Rectangle {y:22;width:42;height:44;rotation:38;color:["#3c8178","#b0684a","#6972ac"][index]}}
                                        }
                                    }
                                }
                                Txt {y:84;anchors.horizontalCenter:parent.horizontalCenter;text:modelData;font.bold:ui.o.theme===index}
                                MouseArea {anchors.fill:parent;onClicked:ui.opt("theme",index)}
                            }
                        }
                    }
                }
                Item {width:1;height:9}
                Option {field:"language";label:ui.t("语言","Language");values:[ui.t("跟随系统","System"),"中文","English"]}
                Option {field:"square";label:ui.t("网格视图","Grid layout");values:[ui.l("original"),ui.l("square")];numbers:[false,true]}
            }
            Column {
                visible:prefs.page===1;spacing:1
                Heading{text:ui.t("选片","Culling")}
                Option {field:"advance"}
                Option {field:"rounds";desc:ui.t("两轮选片：Alt+1 先浏览“未浏览”，F 入选或 Alt+2 留待定；之后 Alt+2 集中回看待定。关闭后隐藏这些入口，已有记录保留。","Two-pass culling: Alt+1 browses “New”, F picks, Alt+2 marks “Pending”; Alt+2 then revisits pending shots. History is kept when disabled.")}
                Option {field:"keep";desc:ui.t("暂时隐藏的照片会在重新显示时恢复选中。批量操作只处理当前显示的选中照片。","Batch actions only apply to visible selections.")}
                Heading{text:ui.t("文件与文件夹","Files and folders")}
                Option {field:"flat";values:ui.t(["树状","平铺"],["Tree","Flat"]);numbers:[false,true];desc:ui.t("树状逐层浏览，平铺显示所有子文件夹中的照片。","Flat mode includes all subfolders.")}
                Option {field:"merge"}
                Option {field:"raw";label:ui.t("RAW+JPG 优先显示 RAW 预览","Prefer RAW preview");desc:ui.t("关闭时显示相机直出的 JPG","Otherwise display the camera JPEG.")}
                Option {field:"fold"}
                Option {field:"hints"}
            }
            Column {
                visible:prefs.page===2;spacing:2
                Heading{text:ui.t("照片显示","Display")}
                Option {field:"gpu";label:ui.t("GPU 实时调色","GPU grading");desc:ui.gpu?ui.t("已启用着色器预览","Shader preview enabled"):ui.t("正在使用 CPU 预览","CPU fallback")}
                Option {field:"autoHide";label:ui.t("全屏时自动隐藏工具栏","Hide controls in full screen")}
                Option {field:"hdr";label:ui.t("HDR 高光预览","HDR highlight preview");desc:ui.t("暗房使用 SDR 映射。点击 HDR 在支持的屏幕单独打开 scRGB 原片。","SDR in viewer. Use HDR for a separate scRGB preview on supported displays.")}
                Block {
                    Txt{x:14;height:50;text:ui.t("始终读取原图","Decode original")}
                    Toggle {anchors.right:parent.right;anchors.rightMargin:14;y:13;value:settingsBridge.viewerOriginalNav;onHit:settingsBridge.setViewerOriginalNav(!value)}
                }
                Option {field:"enlarge"}
                Option {field:"seconds";label:ui.t("幻灯片每张停留","Slideshow");values:["2 s","3 s","5 s","10 s"];numbers:[2,3,5,10]}
                Heading{text:ui.t("鼠标与触控板","Mouse and trackpad")}
                Option {field:"wheel";label:ui.t("滚轮","Wheel");values:ui.t(["缩放","切换照片","移动画面"],["Zoom","Next","Pan"])}
                Option {field:"double";label:ui.t("双击照片","Double click");values:[ui.l("zoom"),ui.l("grid")];desc:ui.t("仅作用于预览界面：双击画面在缩放/还原之间切换，或直接返回网格。","Preview only: double-click toggles zoom or returns to the grid.")}
            }
            Column {
                visible:prefs.page===3;spacing:6
                Heading {text:ui.t("拖动左侧手柄排序，点击模块选择显示字段。","Drag handles to reorder. Click a section to select fields.")}
                Repeater {
                    id:sections;model:ui.o.modules
                    Block {
                        id:section
                        required property int index
                        required property string modelData
                        property string key:modelData
                        height:46+(prefs.expanded===key?fields.height+12:0)
                        z:handle.pressed?2:0
                        border.color:handle.pressed?ui.blue:"transparent"
                        transform:Translate {
                            y:handle.delta
                            Behavior on y {enabled:!handle.pressed;NumberAnimation{duration:180;easing.type:Easing.OutCubic}}
                        }
                        Ico {x:15;y:14;icon:"list";width:17;tint:handle.pressed?ui.blue:ui.muted}
                        MouseArea {
                            id:handle
                            width:48;height:46;cursorShape:Qt.SizeVerCursor;preventStealing:true
                            property real start
                            property real delta:0
                            onPressed:e=>start=mapToItem(scroll,0,e.y).y
                            onPositionChanged:e=>{if(pressed)delta=mapToItem(scroll,0,e.y).y-start}
                            onCanceled:delta=0
                            onReleased:e=>{
                                let rows=ui.o.modules.slice(),to=index
                                let target=section.y+delta+23
                                for(let i=0;i<sections.count;i++){
                                    let child=sections.itemAt(i)
                                    if(child && target>=child.y-3)to=i
                                }
                                if(target<0)to=0
                                delta=0
                                if(to===index)return
                                rows.splice(to,0,rows.splice(index,1)[0]);ui.opt("modules",rows)
                            }
                        }
                        Txt {x:53;height:46;text:Words.moduleName(key,ui.o.english)}
                        Btn {x:46;width:parent.width-120;height:46;onHit:prefs.expanded=prefs.expanded===key?"":key}
                        Toggle {x:parent.width-55;y:11;value:!ui.o.hidden.includes(key);onHit:prefs.hide(key)}
                        Flow {
                            id:fields;x:10;y:46;width:parent.width-20;visible:prefs.expanded===key
                            Repeater {
                                model:ui.o.fields[section.key]
                                Btn {required property string modelData;label:ui.l(modelData);active:!ui.o.hidden.includes(section.key+"."+modelData);onHit:prefs.hide(section.key+"."+modelData)}
                            }
                        }
                    }
                }
                Btn {label:ui.t("恢复默认","Reset");tone:ui.blue;onHit:{ui.opt("hidden",[]);ui.opt("modules",["hist","exposure","tags","camera","recipe","file","crop"])}}
            }
            Column {
                visible:prefs.page===4;spacing:3
                Field {id:find;width:scroll.width;search:true;placeholderText:ui.t("搜索快捷键…","Find shortcut…")}
                Option {field:"scheme";label:ui.t("快捷键方案","Scheme");values:["Sift","Lightroom","Photo Mechanic"]}
                Btn {label:ui.t("恢复默认快捷键","Reset shortcuts");tone:ui.blue;onHit:ui.opt("bindings",{})}
                Repeater {
                    model:Object.keys(ui.o.keys).filter(k=>(ui.l(k)+ui.o.keys[k]).toLowerCase().includes(find.text.toLowerCase()))
                    Block {
                        required property string modelData
                        Txt {x:14;height:50;text:ui.l(modelData)}
                        Btn {anchors.right:parent.right;anchors.rightMargin:14;y:10
                            label:active?ui.t("请按新键…（Esc 取消）","Press a new key… (Esc cancels)"):ui.o.keys[modelData]
                            active:Studio.capturing===modelData;color:active?ui.tint:ui.hover
                            onHit:{prefs.forceActiveFocus();Studio.bind(modelData)}}
                    }
                }
            }
            Column {
                visible:prefs.page===5;spacing:4
                Heading {text:"LUT  ·  .cube   .3dl   .png   .vlt"}
                Btn {label:ui.t("提取尼康机内配方（JSON）","Extract Nikon settings (JSON)");onHit:Studio.extractRecipe()}
                Btn {solid:true;label:ui.l("import");onHit:Studio.importLook()}
                Repeater {
                    model:ui.o.looks||[]
                    Row {
                        required property string modelData
                        required property int index
                        Btn {label:modelData;onHit:Studio.setLook(modelData)}
                        Btn {visible:index>=7;icon:"dismiss";tip:ui.t("移出列表，保留文件","Remove from list");onHit:Studio.removeProfile(modelData)}
                    }
                }
            }
            Column {
                visible:prefs.page>=6;spacing:10
                Heading{text:prefs.page===8?"Sift · Photo Sorter    /    PySide6 + Qt Quick":ui.t("本地会话","Local session")}
                Txt{width:scroll.width;wrapMode:Text.Wrap;text:ui.o.store}
                Option {visible:prefs.page===7;field:"tagDirs";desc:ui.t("导出原件或归档入选照片时，带标签的照片会按标签名在目标目录下建立子文件夹。","When exporting or archiving tagged photos, subfolders named after tags are created in the destination.")}
                Txt {visible:prefs.page===7;width:scroll.width;elide:Text.ElideMiddle;text:ui.t("入选归档目录  ","Archive folder  ")+(settingsBridge.favoriteRoot||"—")}
                Txt {visible:prefs.page===7;width:scroll.width;wrapMode:Text.Wrap;color:ui.muted;font.pixelSize:11;text:ui.t("用于核对清单里「入选」照片的复制或移动归档，不会自动整理未标记的照片。","Used for copying/moving picked photos from the review checklist; untagged, unmarked photos are never moved.")}
                Btn {visible:prefs.page===7;label:ui.t("选择归档目录…","Choose archive folder…");onHit:settingsBridge.pickFavoriteRoot()}
                Txt {visible:prefs.page===6;text:ui.o.editor||ui.t("请选择编辑软件","Choose an editor");width:scroll.width;elide:Text.ElideMiddle}
                Btn {visible:prefs.page===6;label:ui.t("选择编辑软件…","Choose editor…");onHit:Studio.chooseEditor()}
                Btn {visible:prefs.page===6;label:ui.t("编辑当前照片副本","Edit a copy");onHit:Studio.editCopy()}
                Txt {visible:prefs.page===7;width:scroll.width;wrapMode:Text.Wrap;color:ui.muted;font.pixelSize:11;text:ui.t("机身偏移用于双机位校时：只影响排序和分组，不修改原片；重置后清除全部机身的校时记录。","Camera offsets align two bodies for sorting/grouping only; originals are untouched. Resetting clears every saved offset.")}
                Btn {visible:prefs.page===7;label:ui.t("重置所有机身偏移","Reset camera offsets");onHit:ui.opt("offsets",{})}
                Repeater {model:prefs.page===7?Object.keys(ui.o.offsets):[];Btn{required property string modelData;label:modelData+"   "+ui.o.offsets[modelData].toFixed(3)+" s  ×";onHit:{let a=Object.assign({},ui.o.offsets);delete a[modelData];ui.opt("offsets",a)}}}
                Txt {visible:prefs.page===8;width:scroll.width;text:ui.t("版本 ","Version ")+(ui.o.version||"2.1.0");color:ui.muted}
                Txt {visible:prefs.page===8;width:scroll.width;wrapMode:Text.Wrap;color:ui.muted;font.pixelSize:11;text:ui.t("本地照片筛选与无损调色工具。遇到问题或有建议，欢迎在 GitHub 反馈。","Local photo culling and non-destructive grading. Feedback and issues are welcome on GitHub.")}
                Btn {visible:prefs.page===8;label:ui.t("反馈问题（GitHub Issues）","Report an issue (GitHub)");onHit:Qt.openUrlExternally("https://github.com/PrismaticDark/photo-sorter/issues")}
                Txt {visible:prefs.page===8;width:scroll.width;height:9}
                Txt {visible:prefs.page===8;width:scroll.width;text:ui.t("可选组件检查","Optional components");font.bold:true;color:ui.muted;font.pixelSize:12}
                Txt {visible:prefs.page===8;width:scroll.width;wrapMode:Text.Wrap;color:ui.muted;font.pixelSize:11;text:(ui.o.deps&&ui.o.deps.length)?ui.t("以下组件未安装，相关功能已降级：","Some components are missing; related features are limited:"):ui.t("所有可选组件均已就绪。","All optional components are available.")}
                Repeater {
                    model:prefs.page===8?(ui.o.deps||[]):[]
                    Column {
                        required property var modelData
                        width:scroll.width;spacing:2
                        Txt {text:modelData.name+"  ·  "+(modelData.impact||modelData.desc||"");width:parent.width}
                        Txt {text:modelData.install;color:ui.blue;font.pixelSize:11;width:parent.width}
                    }
                }
                Btn {visible:prefs.page===6;label:ui.l("export");onHit:ui.run("export")}
            }
        }
    }
    function hide(k){ui.opt("hidden",ui.o.hidden.includes(k)?ui.o.hidden.filter(t=>t!==k):ui.o.hidden.concat(k))}
}
