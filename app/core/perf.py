"""System pressure monitoring used to drive adaptive image quality."""

from __future__ import annotations

import threading
import math
from dataclasses import dataclass

try:
    import psutil
except Exception:  # pragma: no cover - psutil is a hard requirement in practice
    psutil = None  # type: ignore[assignment]


@dataclass(frozen=True)
class PerfSample:
    cpu_percent: float
    mem_percent: float
    mem_available_gb: float
    pressure: float


#: Exponential moving average factor used to smooth the pressure value.
SMOOTH_ALPHA = 0.35

#: Reference amount of available memory (GB) below which pressure ramps up.
MEM_REFERENCE_GB = 4.0

#: 画质模式（与 app/bridge/settings_bridge.py 的 QUALITY_MODES 完全一致）。
QUALITY_MODES = ("auto", "high", "medium", "low")


class PerfMonitor:
    """Samples CPU / memory usage in the background.

    The class is safe to use from multiple threads; all shared state is
    protected by a lock.  Sampling failures never propagate to the caller.
    """

    def __init__(self: "PerfMonitor", interval: float = 1.0) -> None:
        self.interval = float(interval)
        self._lock = threading.Lock()
        self._lifecycle = threading.RLock()
        self._sample_lock = threading.Lock()
        self._cancel = threading.Event()
        self._thread: threading.Thread | None = None
        self._raw_pressure = 0.0
        self._smooth_pressure = 0.0
        self._last: PerfSample | None = None
        self._cpu_prev_call = False
        self._cpu_primed = False
        self._quality_mode = "auto"

    # ------------------------------------------------------------------
    # background thread
    # ------------------------------------------------------------------
    def start(self) -> None:
        with self._lifecycle:
            if self._thread is not None and self._thread.is_alive():
                return
            cancel = threading.Event()
            self._cancel = cancel
            self._thread = threading.Thread(
                target=self._run, args=(cancel,), name="perf-monitor", daemon=True
            )
            self._thread.start()

    def stop(self) -> None:
        with self._lifecycle:
            thread = self._thread
            self._thread = None
            self._cancel.set()
            if (thread is not None and thread.is_alive()
                    and thread is not threading.current_thread()):
                thread.join(timeout=2.0)

    def _run(self, cancel: threading.Event) -> None:
        while not cancel.is_set():
            try:
                self.sample()
            except Exception:
                pass
            if cancel.wait(self.interval):
                break

    # ------------------------------------------------------------------
    # sampling
    # ------------------------------------------------------------------
    def sample(self) -> PerfSample:
        """Take one synchronous sample and return it."""
        # 串行采样：psutil.cpu_percent(interval=None) 的结果依赖上一次调用的
        # 时间点，并发调用会互相污染基线。
        with self._sample_lock:
            cpu = 0.0
            mem = 0.0
            avail = 0.0
            ok = False
            if psutil is not None:
                try:
                    if not self._cpu_primed:
                        # 进程内第一次 cpu_percent(interval=None) 恒为 0.0（没有
                        # 上一次基线），会让首屏画质按「CPU 空闲」满画质解码。
                        # 首测用 50ms 阻塞采样拿到真实值，之后走非阻塞。
                        cpu = float(psutil.cpu_percent(interval=0.05))
                        self._cpu_primed = True
                    else:
                        cpu = float(psutil.cpu_percent(interval=None))
                    vm = psutil.virtual_memory()
                    mem = float(vm.percent)
                    avail = float(vm.available) / (1024.0 ** 3)
                    ok = True
                except Exception:
                    ok = False

            with self._lock:
                if ok:
                    pressure = max(
                        cpu / 100.0 * 0.6 + mem / 100.0 * 0.4,
                        1.0 - avail / MEM_REFERENCE_GB,
                    )
                    pressure = min(1.0, max(0.0, pressure))
                else:
                    # 采样失败时保守地假设中等压力，并把 0.5 真正写入
                    # 平滑状态（与返回的 sample.pressure 保持同源）。
                    pressure = 0.5
                self._raw_pressure = pressure
                self._smooth_pressure = (
                    SMOOTH_ALPHA * pressure + (1.0 - SMOOTH_ALPHA) * self._smooth_pressure
                )
                sample = PerfSample(
                    cpu_percent=cpu,
                    mem_percent=mem,
                    mem_available_gb=avail,
                    pressure=pressure,
                )
                self._last = sample
                return sample

    # ------------------------------------------------------------------
    # properties
    # ------------------------------------------------------------------
    @property
    def pressure(self) -> float:
        """Smoothed pressure value in 0..1."""
        with self._lock:
            return min(1.0, max(0.0, self._smooth_pressure))

    @property
    def quality_mode(self) -> str:
        """当前画质模式（auto / high / medium / low）。"""
        with self._lock:
            return self._quality_mode

    def set_quality_mode(self, mode: str) -> bool:
        """设置画质模式：合法值写入并返回 True；非法值不改动状态并返回 False。"""
        if not isinstance(mode, str):
            return False
        value = mode.strip().lower()
        if value not in QUALITY_MODES:
            return False
        with self._lock:
            self._quality_mode = value
        return True

    @property
    def quality_scale(self) -> float:
        """Quality factor in 0.6 .. 1.0 derived from the smoothed pressure,
        then limited to the interval of the current quality mode."""
        p = self.pressure
        if p < 0.35:
            scale = 1.0
        elif p <= 0.75:
            scale = 1.0 - (p - 0.35) / (0.75 - 0.35) * 0.25
        else:
            scale = 0.75 - (p - 0.75) / (1.0 - 0.75) * 0.15
        with self._lock:
            mode = self._quality_mode
        if mode == "high":
            lo, hi = 0.95, 1.0
        elif mode == "medium":
            lo, hi = 0.78, 0.88
        elif mode == "low":
            lo, hi = 0.62, 0.70
        else:  # auto：完全交给压力推导
            lo, hi = 0.6, 1.0
        return min(hi, max(lo, scale))

    def decode_edge(self, view_px: int, dpr: float = 1.0) -> int:
        """Target decode edge length (pixels) for the current quality level."""
        try:
            px = float(view_px)
            ratio = float(dpr)
        except (TypeError, ValueError):
            return 0
        if not (math.isfinite(px) and math.isfinite(ratio)) or px <= 0 or ratio <= 0:
            return 0
        target = px * ratio
        edge = target * self.quality_scale
        lo = max(1, int(target * 0.6))
        hi = max(lo, int(target * 1.5))
        edge = min(float(hi), max(float(lo), edge))
        return int(edge)
