import QtQuick
import glass

// Only the transient grid model mutates here. A full projection is already on disk.
QtObject {
    id: motion
    required property var grid
    required property var rows
    required property var workspace
    property var queue: []
    property var batch: null
    property int target: -1
    property int position: 0
    property int cursor: 0
    property int epoch: 0
    property int cadence: 100
    property int flight: 300
    property real elapsed: 0
    property real shift: 0
    property int shiftStart: -1
    property bool conveyor: false
    property int gathered: 0
    property int baseAmount: 1
    property int nextTask: 0
    property int firstIndex: 0
    property bool active: false
    // 流式模式：识别进行中反复 feed() 追加新发现的分组，队列播空只暂停不结算，
    // 等识别结束由工作区直接定稿折叠（避免识别完还要再慢放一遍动画）。
    property bool streaming: false
    property var claimed: ({})
    signal settled()

    function start(groups) {
        cancel()
        streaming = false
        let membership = {}
        for (let group of groups) {
            if (group.manual) continue
            for (let mid of group.ids) membership[mid] = group
        }
        let tasks = []
        for (let item of workspace.displayItems) {
            let group = membership[item.mediaId]
            if (!group) continue
            if (!group.order) {
                group.order = []
                tasks.push(group)
            }
            group.order.push(item.mediaId)
        }
        queue = tasks.filter(g => g.order.length > 1)
        nextTask = firstIndex = 0
        active = true
        advance()
    }
    function beginStream() {
        cancel()
        streaming = true
        claimed = {}
        nextTask = firstIndex = 0
        active = false
    }
    // 把新发现的临时分组（ids 已按当前展示顺序排好，ids[0] 为封面）追加进动画队列。
    // 已经聚拢/排队的成员会被跳过，因此同一个组后续新加入的成员只会补播新增部分。
    function feed(groups) {
        if (!streaming) return
        const items = workspace.displayItems
        let present = {}
        for (let item of items) {
            if (item && !item.isFolder) present[item.mediaId] = true
        }
        let added = false
        for (let group of groups) {
            if (!group || group.manual) continue
            let ids = group.ids
            if (!ids || ids.length < 2) continue
            let cover = ids[0]
            if (!present[cover]) continue
            let fresh = []
            claimed[cover] = true
            for (let k = 1; k < ids.length; ++k) {
                let id = ids[k]
                if (!present[id] || claimed[id]) continue
                fresh.push(id)
                claimed[id] = true
            }
            if (!fresh.length) continue
            // 同一个封面还在排队、尚未开播的任务直接追加成员：后台扫描顺序与展示
            // 顺序一致，新成员的展示位置一定排在旧成员之后，直接追加仍保持顺序。
            let pending = null
            for (let i = nextTask; i < queue.length; ++i) {
                if (queue[i].order[0] === cover) { pending = queue[i]; break }
            }
            if (pending) {
                for (let id of fresh) pending.order.push(id)
            } else {
                let order = [cover]
                for (let id of fresh) order.push(id)
                queue.push({ order: order })
                added = true
            }
        }
        if (added && !active) {
            active = true
            advance()
        }
    }
    function cancel() {
        clock.stop()
        shift = 0
        conveyor = false
        epoch++
        active = false
        streaming = false
        claimed = {}
        target = -1
        batch = null
        queue = []
    }
    function advance() {
        while (true) {
            if (nextTask >= queue.length) {
                batch = null
                target = -1
                conveyor = false
                shift = 0
                if (streaming) {
                    clock.stop()
                    active = false
                    return
                }
                cancel()
                settled()
                return
            }
            batch = queue[nextTask++]
            const items = workspace.displayItems
            let at = streaming ? 0 : firstIndex
            while (at < items.length && items[at].mediaId !== batch.order[0]) at++
            if (at >= items.length || at >= rows.count) {
                if (streaming) { batch = null; continue }
                cancel()
                settled()
                return
            }
            target = at
            firstIndex = at + 1
            position = 1
            cursor = at + 1
            // 流式模式下同一封面会分多批续播，角标要在已有数量上累加。
            baseAmount = Math.max(1, Number(rows.get(at).amount) || 0)
            gathered = baseAmount
            grid.forceLayout()
            let dest = grid.itemAtIndex(target)
            if (!dest || dest.y < grid.contentY || dest.y + grid.cellHeight > grid.contentY + grid.height) {
                grid.positionViewAtIndex(target, GridView.Center)
                grid.forceLayout()
            }
            const n = batch.order.length - 1
            const fast = workspace.options.animation === "fast"
            const pressure = Math.max(1, Math.sqrt(workspace.rawItems.length / 160),
                                      Math.sqrt(workspace.groups.length / 6))
            // Keep the first screen intact. Only sample repetitive frames that follow
            // a contiguous burst, never discard an intervening single or another group.
            conveyor = !!(items[at+n] && items[at+n].mediaId === batch.order[n])
            const cap = streaming ? 1000000 : (fast ? 22 : 40)
            let steps = n
            if (conveyor && n > cap) {
                const retained = Math.min(cap-1, Math.max(5,
                    Math.floor(grid.width/grid.cellWidth) * Math.ceil(grid.height/grid.cellHeight) - at%
                    Math.max(1, Math.floor(grid.width/grid.cellWidth))))
                const sample = [], keys = []
                for (let k = retained+1; k <= cap; ++k) {
                    let i = retained + Math.round((k-retained)*(n-retained)/(cap-retained))
                    sample.push(items[at+i])
                    keys.push({photoKey: items[at+i].mediaId, amount: 0})
                }
                let cut = at+retained+1
                items.splice(cut, n-retained, ...sample)
                rows.remove(cut, n-retained)
                rows.insert(cut, keys)
                steps = cap
            }
            batch.steps = steps
            if (streaming) {
                cadence = Math.max(12, Math.min(100, Math.floor(900 / steps)))
                flight = Math.min(180, Math.max(90, cadence * 1.5))
                elapsed = -20
            } else {
                cadence = Math.max(1, Math.floor(Math.min((fast ? 1850 : 3980)/steps,
                                  Math.max(fast ? 70 : 98, (fast ? 118 : 220)/pressure))))
                flight = Math.min(360, Math.max(180, cadence * 1.95))
                elapsed = -70
            }
            grid.reportViewport()
            if (!clock.running) clock.start()
            return
        }
    }

    function fly(from, to) {
        if (!from || !to || !(from.thumbSrc || to.thumbSrc)) return
        flying.createObject(grid.contentItem, {
            source: from.thumbSrc || to.thumbSrc, x: from.x + 8, y: from.y + 8,
            tx: to.x + 8, ty: to.y + 8, duration: flight,
            serial: epoch, tilt: position % 2 ? -7 : 6
        })
    }

    function step(dt) {
        elapsed += dt
        if (elapsed < 0) return
        const steps = batch.steps
        const due = Math.min(steps, Math.floor(elapsed/cadence)+1)
        const order = batch.order
        if (position <= due) {
            let flown = 0
            while (position <= due) {
                if (!conveyor) {
                    while (cursor < rows.count && rows.get(cursor).photoKey !== order[position]) cursor++
                    if (cursor >= rows.count) {
                        if (streaming) { position = steps + 1; break }
                        cancel(); settled(); return
                    }
                }
                let span = conveyor ? due-position+1 : 1
                if (flown++ < 2) fly(grid.itemAtIndex(cursor), grid.itemAtIndex(target))
                shiftStart = cursor
                rows.remove(cursor, span)
                workspace.displayItems.splice(cursor, span)
                position += span
            }
            if (position % 5 === 0) grid.reportViewport()
        }
        // One shared linear displacement; no per-cell transitions restarting
        // between arrivals. Row starts enter at the right edge, never diagonally.
        shift = conveyor ? Math.max(0, position - 1 - elapsed/cadence) : 0
        let landed = Math.max(0, Math.min(steps, (elapsed-flight*.65)/cadence+1))
        let total = baseAmount + Math.floor(landed * (order.length-1) / steps)
        if (total !== gathered) {
            gathered = total
            rows.setProperty(target, "amount", total)
        }
        // 流式模式：如果后面还有排队的分组，不等上一批飞行落地就开始下一批，
        // 让识别期间的聚拢动画连续不断；没有积压时稍微等飞行收尾再进入空闲。
        const queued = streaming && nextTask < queue.length
        const tail = streaming ? (queued ? 0 : 16) : 45
        if (elapsed >= (steps-1)*cadence + (queued ? 0 : flight) + tail) {
            shift = 0
            advance()
        }
    }
    property FrameAnimation clock: FrameAnimation {
        onTriggered: motion.step(Math.min(100, frameTime * 1000))
    }
    property Component flying: Component {
        Image {
            id: flyer
            required property real tx
            required property real ty
            required property int duration
            required property int serial
            required property real tilt
            visible: motion.epoch === serial
            width: motion.grid.cellWidth - 16; height: width
            asynchronous: true; cache: true
            z: 4; clip: true; fillMode: Image.PreserveAspectCrop
            Rectangle { anchors.fill: parent; color: "transparent"; border.color: "#ddffffff"; border.width: 3; radius: 4 }
            ParallelAnimation {
                running: true
                NumberAnimation { target: flyer; property: "x"; to: flyer.tx; duration: flyer.duration; easing.type: Easing.InOutCubic }
                NumberAnimation { target: flyer; property: "y"; to: flyer.ty; duration: flyer.duration; easing.type: Easing.OutCubic }
                NumberAnimation { target: flyer; property: "rotation"; to: flyer.tilt; duration: flyer.duration; easing.type: Easing.OutQuad }
                NumberAnimation { target: flyer; property: "scale"; to: .84; duration: flyer.duration; easing.type: Easing.InOutQuad }
                onFinished: flyer.destroy()
            }
        }
    }
}
