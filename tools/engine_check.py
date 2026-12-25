#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""统一优先级引擎单元自检（纯 Python，无需 Qt）。

用法：
    python tools/engine_check.py
"""
from __future__ import annotations

import sys
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.core.engine import Priority, TaskEngine, default_worker_count  # noqa: E402

PASS = 0
FAIL = 0


def check(name: str, cond: bool, note: str = "") -> None:
    global PASS, FAIL
    if cond:
        PASS += 1
        print(f"  [OK]   {name}" + (f"  -> {note}" if note else ""))
    else:
        FAIL += 1
        print(f"  [FAIL] {name}" + (f"  -> {note}" if note else ""))


def test_priority() -> None:
    print("=== 优先级 / 同级 FIFO ===")
    eng = TaskEngine(workers=1, name="t_prio")
    gate = threading.Event()
    started = threading.Event()

    def blocker() -> None:
        started.set()
        gate.wait(3.0)

    eng.submit(blocker, lane=Priority.CURRENT)
    started.wait(2.0)
    order: list[str] = []

    def rec(tag: str) -> None:
        order.append(tag)

    # 乱序提交：背景、预取、视口、当前 各一个 + 同级两个验证 FIFO
    eng.submit(rec, "bg", lane=Priority.BACKGROUND)
    eng.submit(rec, "pre", lane=Priority.PREFETCH)
    eng.submit(rec, "view-1", lane=Priority.VIEWPORT)
    eng.submit(rec, "cur", lane=Priority.CURRENT)
    eng.submit(rec, "view-2", lane=Priority.VIEWPORT)
    gate.set()
    eng.wait_idle(3.0)
    check("出队顺序 = P0 > P1 > P2 > P3", order == ["cur", "view-1", "view-2", "pre", "bg"], str(order))

    # 同级按 order 从小到大
    order.clear()
    eng.submit(rec, "far", lane=Priority.VIEWPORT, order=10)
    eng.submit(rec, "near", lane=Priority.VIEWPORT, order=1)
    eng.submit(rec, "mid", lane=Priority.VIEWPORT, order=5)
    eng.wait_idle(3.0)
    check("同级按 order 排序", order == ["near", "mid", "far"], str(order))
    eng.shutdown()


def test_budget() -> None:
    print("=== 固定工人数 / 并发上限 ===")
    eng = TaskEngine(workers=3, name="t_budget")
    lock = threading.Lock()
    cur = [0]
    peak = [0]
    done = [0]

    def work() -> None:
        with lock:
            cur[0] += 1
            peak[0] = max(peak[0], cur[0])
        time.sleep(0.05)
        with lock:
            cur[0] -= 1
            done[0] += 1

    for _ in range(12):
        # P0（当前大图 / 当前目录列举）可以占满全部工人
        eng.submit(work, lane=Priority.CURRENT)
    eng.wait_idle(5.0)
    check("P0 并发峰值 = 工人数 3", peak[0] == 3, f"peak={peak[0]}")
    check("12 个任务全部完成", done[0] == 12, f"done={done[0]}")

    # 低优先级泳道必须给 P0 预留空闲工人：3 工人 → 低优先级最多 2 并发
    peak[0] = 0
    cur[0] = 0
    for _ in range(8):
        eng.submit(work, lane=Priority.VIEWPORT)
    eng.wait_idle(5.0)
    check("低优先级泳道给 P0 预留 1 条（峰值 = 2）", peak[0] == 2, f"peak={peak[0]}")

    # 预留生效：低优先级占满时，P0 任务立刻被空闲工人接走，不排队
    gate = threading.Event()
    started_low = []
    for _ in range(4):
        eng.submit(lambda: (started_low.append(1), gate.wait(3.0)), lane=Priority.VIEWPORT)
    time.sleep(0.1)
    grabbed = threading.Event()
    t0 = time.perf_counter()
    eng.submit(lambda: grabbed.set(), lane=Priority.CURRENT)
    ok = grabbed.wait(0.5)
    dt = (time.perf_counter() - t0) * 1000
    gate.set()
    eng.wait_idle(5.0)
    check("低优先级占满时 P0 立刻开跑（预留工人）", ok and dt < 200, f"{dt:.1f} ms")

    # 泳道限流：把 VIEWPORT 限到 1
    eng.set_lane_limit(Priority.VIEWPORT, 1)
    peak[0] = 0
    cur[0] = 0
    for _ in range(4):
        eng.submit(work, lane=Priority.VIEWPORT)
    eng.wait_idle(5.0)
    check("set_lane_limit(1) 串行执行", peak[0] == 1, f"peak={peak[0]}")
    eng.set_lane_limit(Priority.VIEWPORT, None)

    # 泳道挂起：挂起期间不执行，放开后执行
    ran = threading.Event()
    eng.set_lane_paused(Priority.PREFETCH, True)
    eng.submit(lambda: ran.set(), lane=Priority.PREFETCH)
    time.sleep(0.15)
    check("挂起泳道不执行", not ran.is_set())
    eng.set_lane_paused(Priority.PREFETCH, False)
    check("放开后立刻执行", ran.wait(1.0))
    check("默认工人数 = max(2, min(6, cpu-2))",
          default_worker_count() == max(2, min(6, (__import__("os").cpu_count() or 4) - 2)),
          f"workers={default_worker_count()}")
    eng.shutdown()


def test_generation_cancel() -> None:
    print("=== 代际作废 / 取消 / 协同自检 ===")
    eng = TaskEngine(workers=1, name="t_gen")
    gate = threading.Event()
    started = threading.Event()
    eng.submit(lambda: (started.set(), gate.wait(3.0)), lane=Priority.CURRENT)
    started.wait(2.0)

    done: list[str] = []
    dropped: list[str] = []
    gen = eng.bump_generation("folder")  # 1
    eng.submit(lambda: done.append("old"), lane=Priority.VIEWPORT,
               channel="folder", generation=gen, on_drop=lambda: dropped.append("old"))
    eng.bump_generation("folder")        # 2 → old 过期
    eng.submit(lambda: done.append("new"), lane=Priority.VIEWPORT, channel="folder",
               generation=2, on_drop=lambda: dropped.append("new"))
    gate.set()
    eng.wait_idle(3.0)
    check("旧代任务未执行、走 on_drop", done == ["new"] and dropped == ["old"],
          f"done={done} dropped={dropped}")

    # 运行中任务：自检 stale() 后提前返回，结果按丢弃处理
    got: list[str] = []
    drops: list[str] = []

    def loop_work() -> str:
        task = eng.current_task()
        for _ in range(200):
            if task is not None and task.stale():
                return "aborted"
            time.sleep(0.005)
        return "finished"

    gen2 = eng.bump_generation("scan")
    eng.submit(loop_work, lane=Priority.BACKGROUND, channel="scan", generation=gen2,
               on_done=lambda r: got.append(r), on_drop=lambda: drops.append("loop"))
    time.sleep(0.05)
    eng.bump_generation("scan")
    time.sleep(0.1)
    eng.wait_idle(3.0)
    check("运行中任务自检到过期 → on_drop，不回调 on_done", not got and drops == ["loop"],
          f"got={got} drops={drops}")

    # 手工取消排队任务
    gate.clear()
    started.clear()
    eng.submit(lambda: (started.set(), gate.wait(3.0)), lane=Priority.CURRENT)
    started.wait(2.0)
    cancelled = []
    t = eng.submit(lambda: None, lane=Priority.VIEWPORT,
                   on_drop=lambda: cancelled.append(1))
    t.cancel()
    gate.set()
    eng.wait_idle(3.0)
    check("cancel(排队中) → on_drop 立刻触发一次", cancelled == [1], str(cancelled))
    eng.shutdown()


def test_dedupe_error_shutdown() -> None:
    print("=== 去重 / 异常 / 关闭 ===")
    eng = TaskEngine(workers=2, name="t_misc")
    gate = threading.Event()
    started = threading.Event()
    eng.submit(lambda: (started.set(), gate.wait(3.0)), lane=Priority.CURRENT)
    started.wait(2.0)
    calls: list[int] = []
    t1 = eng.submit(lambda: calls.append(1), lane=Priority.PREFETCH, key=("thumb", 7))
    t2 = eng.submit(lambda: calls.append(2), lane=Priority.VIEWPORT, key=("thumb", 7))
    check("同 key 去重返回同一任务句柄", t1 is t2)
    gate.set()
    eng.wait_idle(3.0)
    check("同 key 只执行一次", calls == [1], str(calls))

    errs: list[str] = []
    eng.submit(lambda: 1 / 0, lane=Priority.VIEWPORT, on_error=lambda e: errs.append(type(e).__name__))
    eng.wait_idle(2.0)
    check("异常走 on_error 且不杀工人", errs == ["ZeroDivisionError"], str(errs))
    still_ok = []
    eng.submit(lambda: still_ok.append(True), lane=Priority.VIEWPORT)
    eng.wait_idle(2.0)
    check("异常之后工人仍可用", still_ok == [True])

    st = eng.stats()
    check("统计口径：submitted = completed+failed+dropped+cancelled",
          st["submitted"] == st["completed"] + st["failed"] + st["dropped"] + st["cancelled"],
          str({k: st[k] for k in ("submitted", "completed", "failed", "dropped", "cancelled")}))

    # 关闭：排队任务作废并等线程退出
    eng2 = TaskEngine(workers=1, name="t_shut")
    gate2 = threading.Event()
    started2 = threading.Event()
    eng2.submit(lambda: (started2.set(), gate2.wait(3.0)), lane=Priority.CURRENT)
    started2.wait(2.0)
    drops2 = []
    eng2.submit(lambda: None, lane=Priority.VIEWPORT, on_drop=lambda: drops2.append("q"))
    t = time.perf_counter()
    gate2.set()
    eng2.shutdown(timeout=2.0)
    check("shutdown 作废排队任务并等待退出", drops2 == ["q"] and time.perf_counter() - t < 2.0,
          f"drops={drops2}")
    late = eng2.submit(lambda: None, on_drop=lambda: drops2.append("late"))
    check("关闭后再提交直接走 on_drop", late.state == "dropped" and "late" in drops2, late.state)


def main() -> int:
    test_priority()
    test_budget()
    test_generation_cancel()
    test_dedupe_error_shutdown()
    print("=== 汇总 ===")
    print(f"检查项：{PASS + FAIL}，通过 {PASS}，失败 {FAIL}")
    return 1 if FAIL else 0


if __name__ == "__main__":
    raise SystemExit(main())