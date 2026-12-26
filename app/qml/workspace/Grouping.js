// Projection uses only members in the current filter. Persistent covers stay unchanged.
function project(list, folders, gathering) {
    let byKey = {}, membership = {}, display = [], visible = [], keys = []
    for (let m of list) byKey[m.mediaId] = m
    for (let g of root.groups) {
        const ids = g.ids.filter(mid => byKey[mid])
        if (!ids.length) continue
        const group = { ids: ids, cover: g.cover, total: g.ids.length, manual: g.manual }
        for (let mid of ids) membership[mid] = group
    }
    if (root.inside && !membership[root.inside]) root.inside = 0
    if (root.expanded && !membership[root.expanded]) root.expanded = 0
    function push(m, key, count) {
        display.push(m)
        keys.push({photoKey: key, amount: count})
        if (!m.isFolder) {
            m.itemIndex = visible.length
            visible.push(m)
        }
    }
    if (!root.inside) {
        for (let i = 0; i < folders.length; i++) {
            byKey[-1-i] = folders[i]
            push(folders[i], -1-i, 0)
        }
    }
    const collapsed = root.after && root.virtual && !root.inside
    let remap = {}
    for (let item of list) {
        let mid = item.mediaId, g = membership[mid]
        if (root.inside && membership[root.inside] !== g) continue
        if (!collapsed || !g || (gathering && !g.manual)) {
            push(item, mid, 0)
            continue
        }
        if (g.placed) continue
        g.placed = true
        if (root.expanded && membership[root.expanded] === g) {
            for (let id of g.ids) push(byKey[id], id, 0)
        } else {
            let selected = root.fronts[g.cover] || g.cover
            let id = g.ids.indexOf(selected) >= 0 ? selected : g.ids[0]
            byKey[id].stack = g
            push(byKey[id], id, g.total)
            for (let member of g.ids) remap[member] = id
        }
    }
    root.folderShownCount = root.inside ? 0 : folders.length
    root.rawItems = list
    root.items = visible
    root.displayItems = display
    root.membership = membership
    root.byKey = byKey
    let keep = root.selectedIds().map(id => remap[id] || id).filter(id => byKey[id] && (!root.inside || membership[id] === membership[root.inside]))
    if (root.selectionCount) root.setSelectionFromObjects(keep)
    if (root.anchorMediaId) root.anchorMediaId = remap[root.anchorMediaId] || root.anchorMediaId
    sync(keys)
}

function sync(keys) {
    // Match rows by photoKey so surviving covers / singles / folders stay alive.
    // That lets GridView / ListView run displaced / add / remove transitions instead
    // of destroying and recreating the whole middle of the model on every toggle.
    const targetLen = keys.length
    const inTarget = {}
    for (let j = 0; j < targetLen; ++j)
        inTarget[keys[j].photoKey] = true

    let cur = []
    for (let i = 0; i < gridRows.count; ++i)
        cur.push(gridRows.get(i).photoKey)

    // 1) Remove rows that are no longer visible, in contiguous batches (back to front).
    const runs = []
    let i = 0
    while (i < cur.length) {
        if (inTarget[cur[i]]) { ++i; continue }
        let j = i + 1
        while (j < cur.length && !inTarget[cur[j]]) ++j
        runs.push([i, j - i])
        i = j
    }
    for (let r = runs.length - 1; r >= 0; --r)
        gridRows.remove(runs[r][0], runs[r][1])
    cur = cur.filter(k => inTarget[k])

    // 2) Align with target left to right: batch-insert missing keys; move only when order itself changed.
    const inCur = {}
    for (let k of cur) inCur[k] = true
    let pos = 0
    while (pos < targetLen) {
        const want = keys[pos].photoKey
        if (pos < cur.length && cur[pos] === want) { ++pos; continue }
        if (!inCur[want]) {
            const batch = []
            while (pos + batch.length < targetLen) {
                const item = keys[pos + batch.length]
                if (inCur[item.photoKey]) break
                inCur[item.photoKey] = true
                batch.push({ photoKey: item.photoKey, amount: item.amount })
            }
            gridRows.insert(pos, batch)
            for (let b = 0; b < batch.length; ++b)
                cur.splice(pos + b, 0, batch[b].photoKey)
            pos += batch.length
        } else {
            let at = pos + 1
            while (at < cur.length && cur[at] !== want) ++at
            if (at >= cur.length) { ++pos; continue }
            gridRows.move(at, pos, 1)
            cur.splice(pos, 0, cur.splice(at, 1)[0])
            ++pos
        }
    }
    if (gridRows.count > targetLen)
        gridRows.remove(targetLen, gridRows.count - targetLen)

    // 3) Update stack badge counts in place without touching photoKey.
    for (let j = 0; j < targetLen; ++j) {
        if (gridRows.get(j).amount !== keys[j].amount)
            gridRows.setProperty(j, "amount", keys[j].amount)
    }
}

function flip(index, direction) {
    let old = root.displayItems[index]
    if (!old || !old.stack || motion.active || root.streamGather) return false
    const g = old.stack
    if (g.ids.length < 2) return false
    let id = g.ids[(g.ids.indexOf(old.mediaId) + direction + g.ids.length) % g.ids.length]
    const cell = grid.itemAtIndex(index)
    if (cell) cell.flip(direction)
    let next = root.byKey[id]
    root.fronts[g.cover] = id
    next.stack = g
    next.itemIndex = old.itemIndex
    root.items[old.itemIndex] = next
    root.displayItems[index] = next
    gridRows.setProperty(index, "photoKey", id)
    if (root.selected[old.mediaId])
        root.setSelectionFromObjects(root.selectedIds().map(m => m === old.mediaId ? id : m))
    if (root.anchorMediaId === old.mediaId) root.anchorMediaId = id
    grid.reportViewport()
    return true
}

function openGroup(entry, mode) {
    if (motion.active || root.streamGather || !entry.stack) return
    const id = entry.mediaId
    if (mode === "viewer") {
        root.groupRequested(id, entry.stack.ids, false)
        return
    }
    if (!root.inside && !root.expanded) {
        root.returnY = root.viewMode ? listView.contentY : grid.contentY
        root.returnSelection = root.selectedIds()
    }
    root.cancelReveal()
    root.revealGroup(entry)
    root.floating = mode === "floating"
    root.expanded = mode === "inline" ? id : 0
    root.inside = root.expanded ? 0 : id
    root.clearSelection()
    root.rebuild(!!root.expanded)
}

function leave(immediate) {
    if (!immediate && root.revealId && !root.viewMode && root.options.animation !== "off") {
        if (foldAnim.running) return
        revealAnim.stop()
        foldAnim.start()
        return
    }
    root.cancelReveal()
    root.inside = root.expanded = 0
    root.floating = false
    root.setSelectionFromObjects(root.returnSelection)
    root.rebuild()
    root.pendingY = root.returnY
}

function menu(entry, x, y) {
    root.menuId = entry.mediaId
    groupMenu.x = Math.max(6, Math.min(x, root.width - groupMenu.width - 8))
    groupMenu.y = Math.max(6, Math.min(y, root.height - groupMenu.implicitHeight - 8))
    groupMenu.open()
}

function range(ids, scope) {
    let chosen = new Set()
    let hasStack = false
    for (let id of ids) {
        let m = root.byKey[id]
        if (!m) continue
        if (m.stack) {
            hasStack = true
            if (scope === "inside") {
                openGroup(m, "workspace")
                root.feedback("请在组内选择照片后再标记")
                return []
            }
        }
        if (m.stack && scope === "group") {
            for (let member of m.stack.ids) chosen.add(member)
        } else chosen.add(id)
    }
    if (hasStack && scope === "ask") return null
    return Array.from(chosen)
}
