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
    property int nextTask: 0
    property int firstIndex: 0
    property bool active: false
    signal settled()

    function start(groups) {
        cancel()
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
    function cancel() {
        clock.stop()
        shift = 0
        conveyor = false
        epoch++
        active = false
        target = -1
        batch = null
        queue = []
    }
    function advance() {
        if (nextTask >= queue.length) {
            cancel()
            settled()
            return
        }
        batch = queue[nextTask++]
        const items = workspace.displayItems
        while (firstIndex < items.length && items[firstIndex].mediaId !== batch.order[0]) firstIndex++
        target = firstIndex++
        if (target >= rows.count) { cancel(); settled(); return }
        position = 1
        cursor = target + 1
        gathered = 1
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
        conveyor = items[target+n].mediaId === batch.order[n]
        const cap = fast ? 22 : 40
        let steps = n
        if (conveyor && n > cap) {
            const retained = Math.min(cap-1, Math.max(5,
                Math.floor(grid.width/grid.cellWidth) * Math.ceil(grid.height/grid.cellHeight) - target%
                Math.max(1, Math.floor(grid.width/grid.cellWidth))))
            const sample = [], keys = []
            for (let k = retained+1; k <= cap; ++k) {
                let i = retained + Math.round((k-retained)*(n-retained)/(cap-retained))
                sample.push(items[target+i])
                keys.push({photoKey: items[target+i].mediaId, amount: 0})
            }
            let cut = target+retained+1
            items.splice(cut, n-retained, ...sample)
            rows.remove(cut, n-retained)
            rows.insert(cut, keys)
            steps = cap
        }
        batch.steps = steps
        cadence = Math.max(1, Math.floor(Math.min((fast ? 1850 : 3980)/steps,
                          Math.max(fast ? 70 : 98, (fast ? 118 : 220)/pressure))))
        flight = Math.min(360, Math.max(180, cadence * 1.95))
        elapsed = -70
        grid.reportViewport()
        if (!clock.running) clock.start()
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
                    if (cursor >= rows.count) { cancel(); settled(); return }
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
        let total = 1 + Math.floor(landed * (order.length-1) / steps)
        if (total !== gathered) {
            gathered = total
            rows.setProperty(target, "amount", total)
        }
        if (elapsed >= (steps-1)*cadence + flight + 45) {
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
