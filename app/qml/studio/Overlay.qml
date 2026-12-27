import QtQuick
import QtQuick.Controls
import "Words.js" as Words
Item {
    id: overlay
    property string kind:ui.modal
    property bool small:["tags","more","sort","presets","selection"].includes(kind)
    property bool isPalette:kind==="palette"||kind==="replace"
    property bool prefs:kind==="settings"
    property bool editor:["edit","filters"].includes(kind)
    property string tagId:""
    property string shade:ui.o.colors[0]
    Rectangle {anchors.fill:parent;color:small||editor?"transparent":"#58000000"}
    MouseArea {anchors.fill:parent;onClicked:ui.leaveOverlay()}
    Card {
        id:card
        visible:!editor
        width:small?254:prefs?Math.min(742,parent.width-60):isPalette?600:kind==="export"?470:390
        height:small?Math.min(parent.height-125,smallList.height+18):prefs?Math.min(parent.height-42,546):isPalette?Math.min(parent.height-60,490):form.height+38
        x:small?parent.width-width-(kind==="tags"?174:24):(parent.width-width)/2
        y:small?80:(parent.height-height)/2-(isPalette?Math.min(22,(parent.height-height)/4):0)
        radius:small?13:19
        MouseArea {anchors.fill:parent}
        Loader {anchors.fill:parent;active:prefs;source:"Preferences.qml"}
        Item {
            anchors.fill:parent;visible:overlay.isPalette
            Field {
                id:cmd;x:12;y:5;width:parent.width-24;height:43;search:true
                placeholderText:kind==="replace"?ui.t("换一张照片…","Replace photo…"):ui.t("搜索命令、筛选条件、滤镜或文件名…","Commands, filters or files…")
                background:Item{}
                Keys.onDownPressed:results.incrementCurrentIndex()
                Keys.onUpPressed:results.decrementCurrentIndex()
                onAccepted:if(results.currentItem)results.currentItem.execute()
                onTextChanged:results.currentIndex=0
                Txt {anchors.right:parent.right;anchors.rightMargin:10;height:parent.height;text:"Esc";font.pixelSize:10;color:ui.muted}
            }
            Rectangle {y:51;width:parent.width;height:1;color:ui.line}
            Txt {x:17;y:61;text:ui.t("常用操作","Commands");color:ui.muted;font.pixelSize:11;font.bold:true}
            ListView {
                id:results;x:6;y:81;width:parent.width-18;height:parent.height-y-35;clip:true
                model:kind==="replace"?Studio.candidates(cmd.text):overlay.isPalette?overlay.commands(cmd.text):[]
                delegate:Rectangle {
                    required property var modelData
                    required property int index
                    width:results.width;height:36;radius:9
                    color:ListView.isCurrentItem?ui.solidBlue:"transparent"
                    function execute(){overlay.exec(modelData.key)}
                    Ico {x:14;y:10;icon:modelData.icon||"";tint:index===results.currentIndex?"white":ui.muted;width:15}
                    Txt {x:44;width:parent.width-145;height:parent.height;text:modelData.name;color:index===results.currentIndex?"white":ui.ink}
                    Txt {anchors.right:parent.right;anchors.rightMargin:12;height:parent.height;text:ui.o.keys[modelData.key]||"";font.bold:true;font.pixelSize:11;color:index===results.currentIndex?"white":ui.muted}
                    MouseArea {anchors.fill:parent;hoverEnabled:true;onPositionChanged:results.currentIndex=index;onClicked:parent.execute()}
                }
                ScrollBar.vertical:ScrollBar{}
            }
            Rectangle {y:parent.height-35;width:parent.width;height:1;color:ui.line}
            Txt {x:17;y:parent.height-27;text:ui.t("↑   ↓   选择      ↵   执行      Esc   关闭","↑  ↓  Select       ↵  Run       Esc  Close");font.pixelSize:11;color:ui.muted}
        }
        Flickable {
            anchors.fill:parent;anchors.margins:8;clip:true;visible:small;contentHeight:smallList.height
            Column {
                id:smallList;width:parent.width;spacing:4
                Txt {
                    visible:kind==="tags";x:6;height:26;font.bold:true
                    text:ui.l("tags")+"  ·  "+(ui.viewing?1:ui.st.selected||(ui.cur.mediaId?1:0))+ui.t(" 张"," photos")
                }
                Repeater {
                    model:kind==="selection"?(ui.o.rounds?["total","pick","reject","unmarked","new","pending"]:["total","pick","reject","unmarked"]):[]
                    Btn {
                        required property string modelData
                        width:smallList.width;active:(ui.st.filters.status||"total")===modelData
                        label:ui.l(modelData)+"   "+(ui.st.stats[modelData]||0)
                        onHit:{Studio.leave();Studio.filter("status",modelData==="total"?"":modelData);ui.leaveOverlay()}
                    }
                }
                Repeater {
                    model:kind==="tags"?Object.keys(ui.o.tags):[]
                    Rectangle {
                        required property string modelData
                        property var tag:ui.o.tags[modelData]||{}
                        width:smallList.width;height:28;color:"transparent"
                        Txt {x:4;height:28;text:{ui.st.revision;ui.v.mid;return ["","−","✓"][Studio.tagState(modelData)]}}
                        Rectangle{x:26;y:10;width:9;height:9;radius:5;color:parent.tag.color||"transparent"}
                        Txt {x:44;width:145;height:28;text:parent.tag.name||""}
                        MouseArea {anchors.fill:parent;onClicked:Studio.tag(modelData);cursorShape:Qt.PointingHandCursor}
                        Btn {anchors.right:parent.right;icon:"more";onHit:{tagId=modelData;tagName.text=tag.name;shade=tag.color}}
                    }
                }
                Row {
                    visible:kind==="tags";spacing:3
                    Field {id:tagName;width:201;placeholderText:ui.l("addTag");onAccepted:add.hit()}
                    Btn {id:add;label:tagId?"✓":"＋";width:30;onHit:{
                        if(!tagName.text.trim())return
                        let tid=Studio.saveTag(tagId,tagName.text,shade)
                        if(!tagId&&tid&&ui.cur.mediaId)Studio.tag(tid)
                        tagName.clear();tagId=""
                    }}
                }
                Row {
                    visible:kind==="tags";spacing:8;x:5
                    Repeater {
                        model:ui.o.colors
                        Rectangle {required property string modelData;width:20;height:20;radius:10;color:modelData;border.color:shade===modelData?ui.ink:"transparent";border.width:2;MouseArea{anchors.fill:parent;onClicked:shade=modelData}}
                    }
                }
                Btn {visible:!!tagId;label:ui.t("删除标签…","Delete tag…");tone:"#ff453a";onHit:{Studio.requestDeleteTag(tagId);tagId="";tagName.clear()}}
                Repeater {
                    model:kind==="more"?["folder","file","review","undo","redo","first","second","resume","raw","align","presets","refresh","settings","advanced"]:kind==="sort"?ui.t(["文件名 ↑","文件名 ↓","拍摄时间 ↑（旧→新）","星级 ↓（高→低）","文件大小 ↓（大→小）","拍摄时间 ↓（新→旧）","星级 ↑（低→高）","文件大小 ↑（小→大）"],["Name ↑","Name ↓","Time ↑ (old→new)","Stars ↓ (high→low)","Size ↓ (big→small)","Time ↓ (new→old)","Stars ↑ (low→high)","Size ↑ (small→big)"]):kind==="presets"?Object.keys(ui.o.presets):[]
                    Btn {
                        required property int index
                        required property string modelData
                        visible:(ui.o.rounds||!["first","second"].includes(modelData))&&(modelData!=="resume"||ui.st.paused)
                        width:smallList.width;active:kind==="sort"&&ui.st.sort===index
                        label:kind==="more"?ui.l(modelData):modelData
                        onHit:{
                            if(kind==="more")ui.run(modelData)
                            else{Studio.filter(kind==="sort"?"sort":"preset",kind==="sort"?index:modelData);ui.leaveOverlay()}
                        }
                        Btn {visible:kind==="presets";anchors.right:parent.right;icon:"dismiss";glyph:12;onHit:Studio.preset(modelData,true)}
                    }
                }
                Btn {visible:kind==="presets";label:"＋ "+ui.l("save");width:smallList.width;onHit:ui.pop("preset")}
            }
        }
        Column {
            id:form;visible:!small&&!prefs&&!isPalette;x:20;y:17;width:parent.width-40;spacing:12
            Txt {text:kind==="preset"?ui.l("presets"):ui.l(kind);font.bold:true;font.pixelSize:16}
            Field {id:presetName;visible:kind==="preset";width:parent.width;placeholderText:ui.l("presets");onAccepted:go.hit()}
            property var params:["filter","light","curve"]
            property var clock:kind==="align"?Studio.alignment():({})
            Txt {visible:kind==="align";width:parent.width;wrapMode:Text.Wrap;text:ui.t("参考机身  ","Reference  ")+(form.clock.reference||"")+"\n"+(form.clock.target||"")+"  "+Number(form.clock.offset||0).toFixed(3)+" s\n"+ui.t("仅用于排序和分组，不写入原片。","Sort and group only. No EXIF changes.")}
            Repeater {
                model:kind==="paste"?["filter","light","curve","crop","angle","rotation"]:[]
                Btn {required property string modelData;label:(active?"✓   ":"     ")+ui.l(modelData);active:form.params.includes(modelData);onHit:form.params=active?form.params.filter(t=>t!==modelData):form.params.concat(modelData)}
            }
            Column {
                id:exportBox
                visible:kind==="export"
                width:parent.width;spacing:6
                property var plan:{ ui.st.revision; return Studio.exportPlan() }
                property var rows:plan&&plan.entries?plan.entries:[]
                Txt {
                    width:parent.width;wrapMode:Text.Wrap;font.pixelSize:12;color:ui.muted
                    text:!exportBox.plan.count?ui.t("当前没有可导出的照片。","Nothing to export.")
                        :exportBox.plan.selected?ui.t("导出范围：本次勾选的 ","Export: selected ")+exportBox.plan.count+ui.t(" 项（勾选优先）"," items (selection first)")
                        :ui.t("导出范围：当前焦点照片 ","Export: current focus ")+exportBox.plan.count+ui.t(" 项（未勾选时仅导出当前照片）"," items (current photo only)")
                }
                Txt {
                    visible:!!exportBox.plan.count
                    width:parent.width;wrapMode:Text.Wrap;font.pixelSize:12;color:ui.muted
                    text:ui.t("复制原件 ","Copy originals ")+exportBox.plan.copyCount+ui.t(" 个文件 · 应用调整导出 JPEG "," files · Render JPEG ")+exportBox.plan.bakeCount+ui.t(" 张"," photos")
                }
                Rectangle {
                    visible:exportBox.rows.length>0
                    width:parent.width;height:Math.min(138,exportList.contentHeight+16);radius:9;color:ui.tile;border.color:ui.line
                    ListView {
                        id:exportList
                        x:8;y:6;width:parent.width-16;height:Math.min(124,contentHeight);clip:true
                        model:exportBox.rows
                        delegate: Column {
                            required property var modelData
                            width:exportList.width;spacing:1
                            Txt {width:parent.width;text:modelData.name;elide:Text.ElideMiddle;font.pixelSize:12;color:ui.ink}
                            Txt {
                                visible:modelData.stack>1||!!modelData.pair
                                width:parent.width;wrapMode:Text.Wrap;font.pixelSize:10;color:ui.muted
                                text:(modelData.stack>1?ui.t("堆叠 ","Stack ")+modelData.stack+ui.t(" 张仅导出封面："," — cover only: ")+modelData.members:"")
                                     +(modelData.pair?(modelData.stack>1?"  ·  ":"")+ui.t("配对 RAW+JPG：","Paired RAW+JPG: ")+modelData.pair:"")
                            }
                        }
                        ScrollBar.vertical:ScrollBar{}
                    }
                }
                Txt {
                    visible:exportBox.plan.stacks>0||exportBox.plan.pairs>0
                    width:parent.width;wrapMode:Text.Wrap;font.pixelSize:11;color:ui.muted
                    text:ui.t("规则：堆叠只导出封面；RAW+JPG 配对复制原件时连同配对一起复制，JPEG 每项只导出 1 张。","Rules: stacks export the cover only; paired RAW+JPG copies both files; JPEG renders one per item.")
                }
                Txt {
                    width:parent.width;wrapMode:Text.Wrap;font.pixelSize:11;color:ui.muted
                    text:ui.t("同名文件不会覆盖：自动追加 -1、-2…，完成后汇总成功/失败数量并可打开文件夹。","Existing files are never overwritten: -1, -2… suffixes are added; results are summarized with an open-folder button.")
                }
            }
            Txt {visible:kind==="export";width:parent.width;wrapMode:Text.Wrap;font.pixelSize:11;color:ui.muted;text:ui.t("图片太小？进入照片胶片条可逐张查看堆叠成员；设置→图库可关闭折叠。","Tip: enter a photo's filmstrip to inspect stacked members; disable folding in Settings → Library.")}
            Btn {visible:kind==="export";label:(ui.o.tagDirs?"✓  ":"")+ui.l("tagDirs");active:ui.o.tagDirs;onHit:ui.toggle("tagDirs")}
            Btn {visible:kind==="export";label:ui.t("复制原件…","Copy originals…");onHit:{ui.leaveOverlay();Studio.exportFiles(false)}}
            Btn {id:go;solid:true;label:kind==="export"?ui.t("应用调整并导出 JPEG…","Render JPEG…"):ui.l("save");onHit:{
                if(kind==="preset")Studio.preset(presetName.text,false)
                if(kind==="align")Studio.align()
                if(kind==="paste")Studio.paste(form.params)
                if(kind==="export")Studio.exportFiles(true)
                ui.leaveOverlay()
            }}
        }
    }
    Loader {anchors.fill:parent;active:editor;source:"Editor.qml"}
    function commands(text){
        let q=text.toLowerCase(),all=[],icons={folder:"folder",file:"image",export:"arrowupload",settings:"settings",refresh:"refresh"}
        function add(key,name,extra){
            let hay=(name+" "+(extra||"")).toLowerCase(),i=0
            for(let c of q){i=hay.indexOf(c,i)+1;if(!i)return}
            all.push({key:key,name:name,icon:icons[key]||""})
        }
        let first=["folder","file","undo","redo","export","refresh","raw","settings","review"]
        for(let k of first.concat(Object.keys(ui.o.keys).filter(t=>!first.includes(t)),["advanced","presets"]))add(k,ui.l(k),k+" "+ui.o.keys[k])
        for(let k of (ui.o.rounds?["pick","reject","unmarked","new","pending"]:["pick","reject","unmarked"]))add("status:"+k,ui.t("筛选 · ","Filter · ")+ui.l(k))
        for(let k of Object.keys(ui.o.tags))add("tags:"+k,ui.l("tags")+" · "+ui.o.tags[k].name)
        for(let k of Object.keys(ui.st.facets||{}))for(let a of ui.st.facets[k])add(k+":"+a.label,ui.l(k)+" · "+a.label)
        for(let k of ["general","library","viewer","info","shortcuts","filters","editor","storage","about"])add("page:"+k,ui.l("settings")+" · "+ui.l(k))
        for(let k of ["advance","rounds","keep","fold","merge","enlarge","hdr","hints","square","flat"])add("opt:"+k,ui.l(k))
        for(let f of ui.o.looks||[])add("look:"+f,ui.l("filters")+" · "+f)
        for(let p of Object.keys(ui.o.presets))add("preset:"+p,ui.l("presets")+" · "+p)
        for(let n=0;n<=5;n++)add("stars:"+n,ui.t("筛选 · ","Filter · ")+n+" ★")
        add("opt:gpu","GPU · "+ui.t("实时调色","Live grading"))
        add("external:",ui.t("外部编辑副本","Edit a copy"))
        add("peaking:",ui.t("峰值对焦","Focus peaking"))
        add("reset:",ui.l("reset"))
        return all.concat(Studio.files(text))
    }
    function exec(key){ ui.runCommand(key) }
    function focusInput(){
        if(isPalette)cmd.forceActiveFocus()
        if(kind==="tags")tagName.forceActiveFocus()
        if(kind==="preset")presetName.forceActiveFocus()
    }
    onKindChanged:Qt.callLater(focusInput)
    Component.onCompleted:focusInput()
}
