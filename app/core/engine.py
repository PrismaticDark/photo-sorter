"""统一优先级任务引擎（纯 Python，无 Qt 依赖，可单测）。

为什么需要它
------------
旧版把后台工作散落在 7 个彼此独立的 ``QThreadPool`` / 线程里（缩略图 6 路、
探测 2 路、列表 1 路、预热 1 路、扫描 2 路、查看器当前图 2 路、预取 1 路）。
彼此不知道对方在干什么，极端情况下 6+2+2+1 一起上，把逻辑核全部吃满，
GUI 主线程与 ``QSGRenderThread`` 只能抢时间片 —— 表现就是切目录 / 滚动掉帧。

本引擎把可延迟的后台计算收编到**一个固定规模的线程池**：

* **固定工人数**：默认 ``max(2, min(6, cpu - 2))``（8 逻辑核 → 6 条），
  永远给主线程和渲染线程留出余量；可用环境变量
  ``PHOTO_VIEWER_ENGINE_WORKERS`` 覆盖。
* **四级优先级**（数字越小越先跑）::

      P0 CURRENT    当前查看的大图 / 当前目录列举
      P1 VIEWPORT   视口内缩略图
      P2 PREFETCH   视口外预热、查看器前后预取、悬停预热
      P3 BACKGROUND EXIF / 视频元信息探测、目录树扫描

  同一级内按 ``order``（越小越先）+ 提交先后（FIFO）出队。
* **通道代际作废**：``channel`` + ``generation``。切目录时 ``bump_generation``
  一次，旧代任务出队即丢弃、运行完也丢弃结果，不占算力也不写脏 UI。
  任务内还可以通过 ``task.stale()`` 在耗时步骤之间主动自检。
* **泳道闸门**：``set_lane_paused`` / ``set_lane_limit`` 可以临时挂起或限制
  某一级（例如滚动时把 P1 限到 2 路、暂停 P2/P3），松开立刻恢复满速。
  多个调用方各管各的闸门时用 ``hold_lane`` / ``release_lane``（按 owner
  记账）：滚动松闸不会误放掉视频播放期间的挂起，反之亦然。
* **去重**：带 ``key`` 的任务在排队/运行期间重复提交会直接返回已有任务。

注意：这是**协作式**调度 —— 一旦任务开始执行，Python 无法抢占正在跑的
C 扩展调用；优先级与代际只在「出队前」「关键节点自检」时生效。
"""

from __future__ import annotations

import heapq
import itertools
import os
import threading
import time
import traceback
from enum import IntEnum
from typing import Any, Callable


class Priority(IntEnum):
    """四级优先级：数字越小越优先。"""

    CURRENT = 0      # 当前大图 / 当前目录列举
    VIEWPORT = 1     # 视口内缩略图
    PREFETCH = 2     # 前后预取 / 悬停预热
    BACKGROUND = 3   # EXIF 探测 / 目录树扫描


_LANE_COUNT = 4


def default_worker_count() -> int:
    """默认工人数：给 GUI 与渲染线程留出 2 个逻辑核。"""
    env = os.environ.get("PHOTO_VIEWER_ENGINE_WORKERS", "").strip()
    if env:
        try:
            return max(1, min(32, int(env)))
        except Exception:
            pass
    cpu = os.cpu_count() or 4
    return max(2, min(6, cpu - 2))


class Task:
    """一次提交的后台任务句柄。"""

    __slots__ = (
        "fn", "args", "kwargs", "lane", "order", "seq", "key",
        "channel", "generation", "on_done", "on_error", "on_drop",
        "name", "cancel_event", "_engine", "_heap_seq", "_state",
        "_submitted_at", "_started_at", "_finished_at", "_worker",
    )

    def __init__(self) -> None:
        self.fn: Callable[..., Any] | None = None
        self.args: tuple = ()
        self.kwargs: dict = {}
        self.lane: int = int(Priority.BACKGROUND)
        self.order: float = 0.0
        self.seq: int = 0
        self.key: Any = None
        self.channel: str | None = None
        self.generation: int = 0
        self.on_done: Callable[[Any], None] | None = None
        self.on_error: Callable[[BaseException], None] | None = None
        self.on_drop: Callable[[], None] | None = None
        self.name: str = ""
        self.cancel_event = threading.Event()
        self._engine: "TaskEngine | None" = None
        self._heap_seq: int = -1
        self._state: str = "new"   # new / queued / running / done / error / dropped / cancelled / superseded
        self._submitted_at: float = 0.0
        self._started_at: float = 0.0
        self._finished_at: float = 0.0
        self._worker: str = ""

    # -- 调用方在任务函数内/外可用的协作接口 ---------------------------------
    @property
    def state(self) -> str:
        return self._state

    @property
    def cancelled(self) -> bool:
        return self.cancel_event.is_set()

    def stale(self) -> bool:
        """任务是否已过期（手工取消 / 通道代际过旧）。耗时步骤之间调用。"""
        if self.cancel_event.is_set():
            return True
        engine = self._engine
        if engine is not None and self.channel is not None:
            if self.generation != engine.generation(self.channel):
                return True
        return False

    def cancel(self) -> None:
        if self._engine is not None:
            self._engine.cancel(self)


class _Stats:
    __slots__ = ("submitted", "completed", "failed", "dropped", "cancelled",
                 "superseded", "wait_total", "exec_total", "exec_max")

    def __init__(self) -> None:
        self.submitted = 0
        self.completed = 0
        self.failed = 0
        self.dropped = 0
        self.cancelled = 0
        self.superseded = 0
        self.wait_total = 0.0
        self.exec_total = 0.0
        self.exec_max = 0.0


class TaskEngine:
    """固定工人数的多级优先级任务引擎。"""

    def __init__(self, workers: int | None = None, name: str = "pve") -> None:
        self._workers_target = max(1, int(workers if workers is not None
                                          else default_worker_count()))
        self._name = str(name)
        self._cond = threading.Condition(threading.Lock())
        self._heaps: list[list[tuple[float, int, Task]]] = [
            [] for _ in range(_LANE_COUNT)
        ]
        self._paused: list[bool] = [False] * _LANE_COUNT
        self._limits: list[int | None] = [None] * _LANE_COUNT
        #: 按 owner 记账的额外闸门：多个调用方（滚动 / 视频播放）互不覆盖
        self._hold_paused: list[set[str]] = [set() for _ in range(_LANE_COUNT)]
        self._hold_limits: list[dict[str, int]] = [{} for _ in range(_LANE_COUNT)]
        #: 始终为 P0 预留的空闲工人数：低优先级泳道最多占用 W - reserved 条
        self._reserved = 1 if self._workers_target >= 3 else 0
        self._running: list[int] = [0] * _LANE_COUNT
        self._running_total = 0
        self._queued_total = 0
        self._pending_keys: dict[Any, Task] = {}
        self._generations: dict[str, int] = {}
        self._seq = itertools.count(1)
        self._stats = _Stats()
        self._closing = False
        self._threads: list[threading.Thread] = []
        self._local = threading.local()
        self._start_threads()

    # ------------------------------------------------------------------ 线程

    def _start_threads(self) -> None:
        for i in range(self._workers_target):
            t = threading.Thread(
                target=self._worker_loop,
                name="%s-worker-%d" % (self._name, i + 1),
                daemon=True,
            )
            t.start()
            self._threads.append(t)

    @property
    def worker_count(self) -> int:
        return self._workers_target

    def _worker_loop(self) -> None:  # pragma: no cover - 线程内执行
        while True:
            task: Task | None = None
            drops: list[Task] = []
            with self._cond:
                while True:
                    task = None
                    # 从高到低找一条「没挂起、没超限、有活」的泳道
                    low_cap = max(0, self._workers_target - self._reserved)
                    for lane in range(_LANE_COUNT):
                        if self._lane_paused_locked(lane):
                            continue
                        # P0 永远可以占满全部工人；低优先级必须给 P0 留出 reserved 条
                        if lane > 0 and self._running_total >= low_cap:
                            continue
                        limit = self._lane_limit_locked(lane)
                        if limit is not None and self._running[lane] >= limit:
                            continue
                        heap = self._heaps[lane]
                        while heap:
                            _order, hseq, cand = heapq.heappop(heap)
                            if cand._state != "queued" or cand._heap_seq != hseq:
                                continue  # 已被提升/取消/替换的旧堆项
                            task = cand
                            break
                        if task is not None:
                            break
                    if task is not None:
                        if self._is_stale(task):
                            task._state = "dropped"
                            task._finished_at = time.perf_counter()
                            self._queued_total = max(0, self._queued_total - 1)
                            self._stats.dropped += 1
                            drops.append(task)
                            if task.key is not None and self._pending_keys.get(task.key) is task:
                                self._pending_keys.pop(task.key, None)
                            task = None
                            # 出锁先把丢弃回调跑掉，再回来接着挑任务
                            break
                        # 正式开跑：占住名额
                        now = time.perf_counter()
                        task._state = "running"
                        task._started_at = now
                        task._worker = threading.current_thread().name
                        self._running[task.lane] += 1
                        self._running_total += 1
                        self._queued_total = max(0, self._queued_total - 1)
                        self._stats.wait_total += max(0.0, now - task._submitted_at)
                        if task.key is not None and self._pending_keys.get(task.key) is task:
                            self._pending_keys.pop(task.key, None)
                        break
                    if self._closing:
                        if self._running_total == 0 and self._queued_total == 0:
                            return
                        # 关闭时把剩余排队任务统一作废
                        leftovers = self._drain_all_locked()
                        drops.extend(leftovers)
                        if not leftovers and self._running_total == 0:
                            return
                    # 被闸门挡住或有任务在跑：等通知（超时兜底防漏唤醒）
                    self._cond.wait(timeout=0.1)
            # 出锁后再回调，回调里允许继续 submit / 加锁
            for t in drops:
                self._invoke_drop(t)
            if task is not None:
                self._execute(task)
            elif drops:
                # 刚清掉一批过期任务：立刻回到挑任务循环，不白等
                continue

    def _execute(self, task: Task) -> None:
        result: Any = None
        error: BaseException | None = None
        ok = False
        self._local.task = task
        try:
            fn = task.fn
            if fn is not None:
                result = fn(*task.args, **task.kwargs)
            ok = True
        except BaseException as exc:  # noqa: BLE001 - 任务失败不能杀工人
            error = exc
        finally:
            self._local.task = None
        now = time.perf_counter()
        stale = self._is_stale(task)
        with self._cond:
            self._running[task.lane] = max(0, self._running[task.lane] - 1)
            self._running_total = max(0, self._running_total - 1)
            task._finished_at = now
            spent = max(0.0, now - task._started_at)
            self._stats.exec_total += spent
            if spent > self._stats.exec_max:
                self._stats.exec_max = spent
            if ok and not stale:
                task._state = "done"
                self._stats.completed += 1
            elif not ok:
                # 任务在跑的过程中被作废导致抛错：按丢弃处理也可以，
                # 但为了调用方计数一致，仍走 on_drop（不当作失败）。
                if stale:
                    task._state = "dropped"
                    self._stats.dropped += 1
                else:
                    task._state = "error"
                    self._stats.failed += 1
            else:
                task._state = "dropped"
                self._stats.dropped += 1
            self._cond.notify_all()
        if not ok and error is not None and not stale:
            if task.on_error is not None:
                try:
                    task.on_error(error)
                except Exception:
                    pass
            return
        if task._state != "done":
            self._invoke_drop(task)
            return
        if task.on_done is not None:
            try:
                task.on_done(result)
            except Exception:
                pass

    def _invoke_drop(self, task: Task) -> None:
        cb = task.on_drop
        if cb is not None:
            try:
                cb()
            except Exception:
                pass

    def _drain_all_locked(self) -> list[Task]:
        out: list[Task] = []
        for lane in range(_LANE_COUNT):
            heap = self._heaps[lane]
            while heap:
                _o, _s, t = heapq.heappop(heap)
                if t._state != "queued":
                    continue
                t._state = "cancelled"
                t._finished_at = time.perf_counter()
                self._stats.cancelled += 1
                if t.key is not None and self._pending_keys.get(t.key) is t:
                    self._pending_keys.pop(t.key, None)
                out.append(t)
        self._queued_total = 0
        return out

    # ------------------------------------------------------------------ 判废

    def generation(self, channel: str) -> int:
        return int(self._generations.get(channel, 0))

    def bump_generation(self, channel: str) -> int:
        """通道代际 +1，返回新代际；旧代任务出队即丢弃。"""
        with self._cond:
            gen = int(self._generations.get(channel, 0)) + 1
            self._generations[channel] = gen
            return gen

    def _is_stale(self, task: Task) -> bool:
        if task.cancel_event.is_set():
            return True
        ch = task.channel
        if ch is not None:
            if task.generation != int(self._generations.get(ch, 0)):
                return True
        return False

    # ------------------------------------------------------------------ 提交

    def submit(
        self,
        fn: Callable[..., Any],
        *args: Any,
        lane: int = int(Priority.BACKGROUND),
        order: float = 0.0,
        key: Any = None,
        channel: str | None = None,
        generation: int | None = None,
        on_done: Callable[[Any], None] | None = None,
        on_error: Callable[[BaseException], None] | None = None,
        on_drop: Callable[[], None] | None = None,
        name: str = "",
        **kwargs: Any,
    ) -> Task:
        """提交一个任务。

        * ``lane``：优先级（``Priority`` 或 int）。
        * ``order``：同泳道内排序键，越小越先跑（默认 0，按提交顺序）。
        * ``key``：去重键；同 key 已在排队/运行则直接返回已有任务。
        * ``channel``/``generation``：通道代际，不匹配即作废；
          ``generation=None`` 时取提交当下该通道的当前代际。
        * 回调一律在**工作线程**里执行，桥接层负责切回主线程 / 合批。
        """
        lane_i = max(0, min(_LANE_COUNT - 1, int(lane)))
        task = Task()
        task.fn = fn
        task.args = args
        task.kwargs = kwargs
        task.lane = lane_i
        task.order = float(order)
        task.key = key
        task.channel = channel
        task.on_done = on_done
        task.on_error = on_error
        task.on_drop = on_drop
        task.name = str(name)
        task._engine = self
        with self._cond:
            if key is not None:
                existing = self._pending_keys.get(key)
                if existing is not None and existing._state in ("queued", "running"):
                    # 同 key 任务已在途：把它提到更高优先级（如需要）后直接复用
                    if existing._state == "queued" and (
                            lane_i < existing.lane
                            or (lane_i == existing.lane and task.order < existing.order)):
                        self._stats.superseded += 1
                        existing.lane = lane_i
                        existing.order = task.order
                        existing._heap_seq = next(self._seq)
                        heapq.heappush(self._heaps[lane_i],
                                       (existing.order, existing._heap_seq, existing))
                        self._cond.notify_all()
                    return existing
            task.seq = next(self._seq)
            task._submitted_at = time.perf_counter()
            task._heap_seq = next(self._seq)
            if channel is not None:
                gen = self._generations.get(channel, 0)
                task.generation = int(gen if generation is None else generation)
            elif generation is not None:
                task.generation = int(generation)
            task._state = "queued"
            self._stats.submitted += 1
            self._queued_total += 1
            if key is not None:
                self._pending_keys[key] = task
            if (self._closing or self._is_stale(task)):
                task._state = "dropped"
                task._finished_at = time.perf_counter()
                self._queued_total = max(0, self._queued_total - 1)
                self._stats.dropped += 1
                if key is not None and self._pending_keys.get(key) is task:
                    self._pending_keys.pop(key, None)
                drop_now = True
            else:
                heapq.heappush(self._heaps[lane_i],
                               (task.order, task._heap_seq, task))
                drop_now = False
                self._cond.notify_all()
        if drop_now:
            self._invoke_drop(task)
        return task

    # ------------------------------------------------------------------ 控制

    def cancel(self, task: Task | None) -> None:
        if task is None:
            return
        task.cancel_event.set()
        with self._cond:
            if task._state == "queued":
                task._state = "cancelled"
                task._finished_at = time.perf_counter()
                self._queued_total = max(0, self._queued_total - 1)
                self._stats.cancelled += 1
                if task.key is not None and self._pending_keys.get(task.key) is task:
                    self._pending_keys.pop(task.key, None)
                self._cond.notify_all()
                drop = True
            else:
                drop = False
        if drop:
            self._invoke_drop(task)

    def cancel_channel(self, channel: str) -> int:
        """把某通道代际 +1（让在途任务作废），返回新代际。"""
        return self.bump_generation(channel)

    def set_lane_paused(self, lane: int, paused: bool) -> None:
        lane_i = max(0, min(_LANE_COUNT - 1, int(lane)))
        with self._cond:
            self._paused[lane_i] = bool(paused)
            self._cond.notify_all()

    def set_lane_limit(self, lane: int, limit: int | None) -> None:
        """设置某泳道最大同时运行数（None = 不限）。"""
        lane_i = max(0, min(_LANE_COUNT - 1, int(lane)))
        with self._cond:
            self._limits[lane_i] = None if limit is None else max(1, int(limit))
            self._cond.notify_all()

    def hold_lane(self, lane: int, owner: str, paused: bool = True,
                  limit: int | None = None) -> None:
        """按 owner 挂起 / 限流某泳道（与 ``set_lane_paused`` 叠加，互不覆盖）。

        * ``paused=True`` 追加本 owner 的挂起；``False`` 撤销本 owner 的挂起。
        * ``limit`` 为整数时限制本 owner 下的并发上限；``None`` 撤销本 owner 的限制。
        生效值是基础闸门与所有 owner 闸门里最严格的那个；``release_lane``
        一次清掉该 owner 的全部挂起与限制。
        """
        lane_i = max(0, min(_LANE_COUNT - 1, int(lane)))
        key = str(owner)
        with self._cond:
            if paused:
                self._hold_paused[lane_i].add(key)
            else:
                self._hold_paused[lane_i].discard(key)
            if limit is None:
                self._hold_limits[lane_i].pop(key, None)
            else:
                self._hold_limits[lane_i][key] = max(1, int(limit))
            self._cond.notify_all()

    def release_lane(self, lane: int, owner: str) -> None:
        """撤销某 owner 对某泳道的全部挂起与并发限制。"""
        lane_i = max(0, min(_LANE_COUNT - 1, int(lane)))
        key = str(owner)
        with self._cond:
            self._hold_paused[lane_i].discard(key)
            self._hold_limits[lane_i].pop(key, None)
            self._cond.notify_all()

    def _lane_paused_locked(self, lane: int) -> bool:
        return bool(self._paused[lane] or self._hold_paused[lane])

    def _lane_limit_locked(self, lane: int) -> int | None:
        values = [v for v in [self._limits[lane],
                              *self._hold_limits[lane].values()]
                  if v is not None]
        return min(values) if values else None

    def set_reserved_slots(self, count: int) -> None:
        """为 P0 预留的空闲工人数（低优先级泳道最多占用 W - count 条）。"""
        with self._cond:
            self._reserved = max(0, min(self._workers_target - 1, int(count)))
            self._cond.notify_all()

    @property
    def reserved_slots(self) -> int:
        return self._reserved

    def current_task(self) -> Task | None:
        """工作线程里取当前正在执行的任务；其它线程返回 None。"""
        return getattr(self._local, "task", None)

    def wait_idle(self, timeout: float | None = None) -> bool:
        """等待所有已提交任务跑完（测试 / 基准 / 退出前用）。"""
        deadline = None if timeout is None else (time.monotonic() + float(timeout))
        with self._cond:
            while self._running_total > 0 or self._queued_total > 0:
                if deadline is not None:
                    left = deadline - time.monotonic()
                    if left <= 0:
                        return False
                    self._cond.wait(timeout=min(left, 0.05))
                else:
                    self._cond.wait(timeout=0.05)
        return True

    def stats(self) -> dict[str, Any]:
        with self._cond:
            queued = [sum(1 for _o, _s, t in self._heaps[l]
                          if t._state == "queued") for l in range(_LANE_COUNT)]
            return {
                "workers": self._workers_target,
                "submitted": self._stats.submitted,
                "completed": self._stats.completed,
                "failed": self._stats.failed,
                "dropped": self._stats.dropped,
                "cancelled": self._stats.cancelled,
                "superseded": self._stats.superseded,
                "running": self._running_total,
                "running_by_lane": list(self._running),
                "queued": self._queued_total,
                "queued_by_lane": queued,
                "avg_wait_ms": (self._stats.wait_total / max(1, self._stats.completed + self._stats.dropped)) * 1000.0,
                "avg_exec_ms": (self._stats.exec_total / max(1, self._stats.completed + self._stats.failed)) * 1000.0,
                "max_exec_ms": self._stats.exec_max * 1000.0,
            }

    def shutdown(self, timeout: float = 3.0) -> None:
        """停止接收新任务，作废排队任务，等工作线程退出（最多等 timeout 秒）。"""
        with self._cond:
            self._closing = True
            leftovers = self._drain_all_locked()
            self._cond.notify_all()
        for t in leftovers:
            self._invoke_drop(t)
        deadline = time.monotonic() + max(0.0, float(timeout))
        for th in self._threads:
            left = deadline - time.monotonic()
            if left <= 0:
                break
            th.join(timeout=left)
        self._threads = []

    @property
    def closing(self) -> bool:
        return self._closing


# ---------------------------------------------------------------------- 单例

_default_lock = threading.Lock()
_default_engine: TaskEngine | None = None


def get_engine() -> TaskEngine:
    """进程级共享引擎（GUI 主线程与各桥接对象共用同一池工人）。"""
    global _default_engine
    eng = _default_engine
    if eng is not None and not eng.closing:
        return eng
    with _default_lock:
        eng = _default_engine
        if eng is None or eng.closing:
            eng = TaskEngine()
            _default_engine = eng
        return eng


def shutdown_default_engine(timeout: float = 3.0) -> None:
    global _default_engine
    with _default_lock:
        eng = _default_engine
        _default_engine = None
    if eng is not None:
        eng.shutdown(timeout=timeout)


def format_exc(exc: BaseException) -> str:
    try:
        return "".join(traceback.format_exception(type(exc), exc, exc.__traceback__))
    except Exception:
        return repr(exc)