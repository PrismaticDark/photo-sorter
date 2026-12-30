"""文件处理流水线内核。

严格分阶段、可核查、失败可回滚：

    阶段一 run_copy_stage    —— 复制（绝不移动），写 .part 后无覆盖提交
    阶段二 run_verify_stage  —— 全量校验，失败时保留双方文件
    阶段三 run_delete_stage  —— 删除（回收站优先；删除前复核源文件未被改动）

复制与删除分属不同函数，调用方在 verify 通过后才允许调用删除阶段，
以杜绝「源文件删了但目标文件不完整」。

安全约定（务必保持）：
* 校验不抽样——每一个复制产物都要比对，未验证的源文件绝不删除。
* 源文件读不到时只标记失败，不删除目标文件（目标可能是唯一幸存副本）。
* 源与目标是同一个文件（8.3 短名 / 符号链接别名）时拒绝复制。
* 删除前复核源文件大小与 mtime，复制后被改动的一律跳过删除。
* 回收站组件缺失时保留原文件并明确报错，绝不静默永久删除。
"""

from __future__ import annotations

import errno
import hashlib
import os
import shutil
import stat
import threading
import uuid
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable, Iterable

LARGE_FILE_BYTES = 1280 * 1024 * 1024

#: 已废弃的抽样阈值：保留常量仅为兼容旧导入。校验现已全量哈希，
#: 任何大小都用完整 sha256，避免“篡改中间 8 字节仍通过”的问题。
FULL_HASH_LIMIT = 64 * 1024 * 1024
_CHUNK = 8 * 1024 * 1024
#: 复制过程中的进度回报粒度
_PROGRESS_CHUNK = 4 * 1024 * 1024


# ---------------------------------------------------------------- 数据结构


@dataclass(frozen=True)
class Job:
    src: str                      # 源文件绝对路径
    action: str                   # "delete" | "move" | "copy"
    dest_dir: str | None = None   # "move"/"copy" 的目标文件夹；"delete" 时为 None
    size: int = 0                 # 源文件字节数（0 表示未知，运行时再取）


@dataclass
class ItemResult:
    src: str
    action: str
    ok: bool
    stage: str                    # 失败发生在哪个阶段："copy" / "verify" / "delete" / ""
    dest: str | None = None       # 复制/移动后的目标路径
    error: str = ""               # 失败原因（中文，可直接展示给用户）；成功时为空
    bytes: int = 0                # 实际处理字节数
    note: str = ""                # 成功备注（中文，如"（已移入回收站）"），不参与失败判定
    fingerprint: str = ""         # 校验通过时的内容指纹，移动删源前复核副本用


@dataclass(frozen=True)
class DeleteGuard:
    source: os.stat_result
    # 直接删除时为 None。移动任务必须提供校验通过的目标和指纹。
    move: ItemResult | None = None

    def check(self, path: str, cancel: threading.Event | None) -> str:
        if self.move is not None:
            result = self.move
            dest = result.dest
            try:
                if (not result.ok or result.src != path or not dest or not result.fingerprint
                        or _same_file(path, dest)):
                    return "无法确认收藏副本，已保留原文件"
                before = os.stat(dest)
                if (before.st_size != self.source.st_size
                        or _fingerprint(dest, cancel=cancel) != result.fingerprint
                        or not _unchanged(before, os.stat(dest))):
                    return "收藏副本已变化或未通过校验，已保留原文件"
            except OSError:
                return "收藏副本已丢失或无法读取，已保留原文件"
        # 先完成可能耗时的副本校验，最后才检查源文件。
        try:
            current = os.stat(path)
        except OSError:
            return "无法确认源文件状态，已跳过删除"
        if not _unchanged(self.source, current):
            return "源文件在核对后已被修改或替换，已跳过删除"
        return ""


@dataclass
class StageReport:
    stage: str                              # "copy" / "verify" / "delete"
    total: int                              # 本阶段计划处理数
    done: int = 0                           # 已完成数
    bytes_total: int = 0
    bytes_done: int = 0
    results: list[ItemResult] = field(default_factory=list)
    cancelled: bool = False
    failed: int = 0
    #: 复制成功瞬间的源文件 (大小, mtime_ns) 快照，键为 _norm_key(源路径)，
    #: 删除阶段用它确认源文件在复制之后没有被改写。
    snapshots: dict[str, tuple[int, int]] = field(default_factory=dict)

    @property
    def ok(self) -> bool:
        """全部成功且未取消。"""
        return (not self.cancelled) and self.failed == 0 and self.done >= self.total


# ---------------------------------------------------------------- 工具函数


def _safe_size(path: str | Path) -> int:
    try:
        return os.path.getsize(path)
    except OSError:
        return 0


def _split_ext(name: str) -> tuple[str, str]:
    p = Path(name)
    stem = p.stem
    suffix = p.suffix
    # 复合扩展名（如 .tar.gz）保持简单：只取最后一个扩展名
    return stem, suffix


def _unique_name(existing: set[str], name: str) -> str:
    """在 existing（归一化文件名）集合中找一个不冲突的文件名。"""
    key = os.path.normcase(name)
    if key not in existing:
        existing.add(key)
        return name
    stem, suffix = _split_ext(name)
    n = 1
    while True:
        cand = f"{stem} ({n}){suffix}"
        cand_key = os.path.normcase(cand)
        if cand_key not in existing:
            existing.add(cand_key)
            return cand
        n += 1


def _cancelled(cancel: threading.Event | None) -> bool:
    return cancel is not None and cancel.is_set()


def _report_progress(
    on_progress: Callable[[str, int, int, str, int, int], None] | None,
    stage: str,
    done: int,
    total: int,
    current: str,
    bytes_done: int,
    bytes_total: int,
) -> None:
    if on_progress is None:
        return
    try:
        on_progress(stage, done, total, current, bytes_done, bytes_total)
    except Exception:
        # 进度回调的异常不应影响流水线
        pass


def _unchanged(before: os.stat_result, after: os.stat_result) -> bool:
    return (stat.S_ISREG(after.st_mode) and os.path.samestat(before, after)
            and before.st_size == after.st_size and before.st_mtime_ns == after.st_mtime_ns)


def _hash_full(path: str, cancel: threading.Event | None = None) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            if _cancelled(cancel):
                raise _Cancelled()
            b = f.read(_CHUNK)
            if not b:
                break
            h.update(b)
    return h.hexdigest()


def _fingerprint(path: str, size: int | None = None,
                 cancel: threading.Event | None = None) -> str:
    """完整 sha256 指纹。

    以前对大于 64MB 的文件只哈希头/中/尾，会导致中间区域被篡改仍判通过；
    现在无论多大都整文件哈希，保证「校验通过」真的等于「字节一致」。
    """
    del size  # 兼容旧签名：大小不再影响算法
    return "sha256:" + _hash_full(path, cancel)


def _stat_snapshot(path: str) -> tuple[int, int] | None:
    """(大小, mtime_ns) 快照，用于删除前确认源文件没被改动。"""
    try:
        st = os.stat(path)
    except OSError:
        return None
    return (st.st_size, st.st_mtime_ns)


# ---------------------------------------------------------------- 清单处理


def split_large_files(
    jobs: Iterable[Job],
    threshold: int = LARGE_FILE_BYTES,
) -> tuple[list[Job], list[Job]]:
    """把清单分成 (普通文件, 大文件) 两组。size 为 0 的用 os.path.getsize 现查。"""
    normal: list[Job] = []
    large: list[Job] = []
    for job in jobs:
        size = job.size
        if size <= 0:
            size = _safe_size(job.src)
        if size > threshold:
            large.append(job)
        else:
            normal.append(job)
    return normal, large


def _norm_key(path: str) -> str:
    """路径归一化键（大小写不敏感 + 绝对路径），用于目标分配与去重。"""
    return os.path.normcase(os.path.abspath(str(path)))


def plan_destinations(jobs: Iterable[Job]) -> list[str | None]:
    """返回与 ``jobs`` 等长的目标路径列表（非 move/copy 项为 None）。

    目标文件名与源文件同名；目标已存在时自动加后缀。**按下标一一对应**，
    因此同一（源，目标目录）的重复任务也会各自分到不同的目标文件名，
    不会互相覆盖、也不会漏复制。每个目标目录只 ``os.scandir`` 一次，
    结果在整批内复用。
    """
    job_list = list(jobs)
    plan: list[str | None] = [None] * len(job_list)
    # 每个目标目录只扫一次磁盘，并复用「已占用名字」集合
    taken_by_dir: dict[str, set[str]] = {}

    for index, job in enumerate(job_list):
        if job.action not in ("move", "copy"):
            continue
        if not job.dest_dir:
            continue
        dest_dir = Path(job.dest_dir)
        src_path = Path(job.src)
        dir_key = _norm_key(dest_dir)
        taken = taken_by_dir.get(dir_key)
        if taken is None:
            taken = set()
            # 磁盘上已存在的名字（含目录/符号链接，按系统大小写规则归一化）都要避让
            try:
                for entry in os.scandir(dest_dir):
                    taken.add(os.path.normcase(entry.name))
            except OSError:
                pass
            taken_by_dir[dir_key] = taken
        name = _unique_name(taken, src_path.name)
        plan[index] = str(dest_dir / name)
    return plan


def _same_file(a: str, b: str) -> bool:
    """判断两个路径是否指向同一个实际文件（含 8.3 短名、junction、符号链接）。"""
    try:
        if os.path.exists(a) and os.path.exists(b):
            return os.path.samefile(a, b)
    except OSError:
        pass
    return os.path.normcase(os.path.realpath(a)) == os.path.normcase(os.path.realpath(b))


def _next_free_dest(dest: str) -> str:
    """目标在运行期间被别人占用时，重新挑一个不冲突的名字。"""
    dest_path = Path(dest)
    taken: set[str] = set()
    try:
        for entry in os.scandir(dest_path.parent):
            taken.add(os.path.normcase(entry.name))
    except OSError:
        return dest
    if os.path.normcase(dest_path.name) not in taken:
        return dest
    return str(dest_path.parent / _unique_name(taken, dest_path.name))


# ---------------------------------------------------------------- 阶段一：复制


def publish_file(src, dest):
    """Publish a complete file on the same volume without replacing a competitor."""
    if os.name == "nt":
        os.rename(src, dest)
    else:
        os.link(src, dest, follow_symlinks=False)
        os.unlink(src)


def move_unique(src: str, dest: str, expected: list[int]) -> str:
    """Move the reviewed file only. Never overwrite a concurrent arrival."""
    candidate = dest
    while True:
        before = os.stat(src, follow_symlinks=False)
        if not stat.S_ISREG(before.st_mode) or expected != [
                before.st_size, before.st_mtime_ns, before.st_dev, before.st_ino]:
            raise OSError("源文件已变化，请刷新后重新核对")
        try:
            publish_file(src, candidate)
            return candidate
        except FileExistsError:
            other = _next_free_dest(dest)
            if other == candidate:
                raise
            candidate = other
        except OSError as exc:
            if exc.errno != errno.EXDEV and getattr(exc, "winerror", None) != 17:
                raise
            # Cross-volume moves require a verified copy before removing the source.
            actual, _ = _copy_one_with_progress(src, candidate, None, "copy", 0, 1,
                                                 0, before.st_size, None)
            copied = os.stat(actual)
            if (_fingerprint(src) != _fingerprint(actual)
                    or not _unchanged(copied, os.stat(actual))
                    or not _unchanged(before, os.stat(src, follow_symlinks=False))):
                raise OSError("跨盘复制校验失败，已保留两份文件")
            os.unlink(src)
            return actual


def _copy_one_with_progress(
    src: str,
    dest: str,
    on_progress: Callable[[str, int, int, str, int, int], None] | None,
    stage: str,
    done: int,
    total: int,
    bytes_done: int,
    bytes_total: int,
    cancel: threading.Event | None,
) -> tuple[str, int]:
    """带字节级进度与取消支持的复制，返回 (实际目标路径, 复制字节数)。

    临时文件名带进程/线程/随机串，避免并发任务互相覆盖同一个 ``.part``；
    提交前再查一次目标是否被别的程序抢先占用，占用就换一个不冲突的名字，
    不再无提示覆盖别人的新文件。
    """
    part_name = (
        f".{Path(dest).name}.{os.getpid()}-{threading.get_ident()}-"
        f"{uuid.uuid4().hex[:8]}.part"
    )
    part_path = Path(dest).with_name(part_name)
    created = False
    try:
        with open(src, "rb") as fsrc, open(part_path, "xb") as fdst:
            created = True
            copied = 0
            while True:
                if _cancelled(cancel):
                    raise _Cancelled()
                buf = fsrc.read(_PROGRESS_CHUNK)
                if not buf:
                    break
                fdst.write(buf)
                copied += len(buf)
                if on_progress is not None:
                    _report_progress(
                        on_progress, stage, done, total, src,
                        bytes_done + copied, bytes_total,
                    )
        shutil.copystat(src, part_path)
        final_dest = dest
        while True:
            if _cancelled(cancel):
                raise _Cancelled()
            try:
                publish_file(part_path, final_dest)
            except FileExistsError:
                candidate = _next_free_dest(dest)
                if candidate == final_dest:
                    raise
                final_dest = candidate
                continue
            break
        return final_dest, copied
    except BaseException:
        try:
            if created and part_path.exists():
                os.remove(part_path)
        except OSError:
            pass
        raise


class _Cancelled(Exception):
    pass


def _describe_oserror(exc: OSError, path: str) -> str:
    if exc.errno == errno.ENOSPC:
        return "磁盘空间不足，无法完成复制"
    if exc.errno == errno.EACCES:
        return "没有权限访问该文件"
    if exc.errno == errno.ENOENT:
        return "源文件不存在"
    if exc.errno == errno.EXDEV:
        return "跨磁盘复制失败"
    return f"操作失败：{exc.strerror or exc}"


def run_copy_stage(
    jobs: Iterable[Job],
    on_progress: Callable[[str, int, int, str, int, int], None] | None = None,
    cancel: threading.Event | None = None,
) -> StageReport:
    """阶段一：把所有 action 为 "move"/"copy" 的文件复制到目标文件夹。"""
    job_list = [j for j in jobs if j.action in ("move", "copy")]
    total = len(job_list)
    report = StageReport(stage="copy", total=total)

    # 规划目标（按下标一一对应，重复任务不会互相覆盖）
    plan = plan_destinations(job_list)

    # 总字节
    for job in job_list:
        size = job.size or _safe_size(job.src)
        report.bytes_total += size

    bytes_done = 0
    for index, job in enumerate(job_list):
        if _cancelled(cancel):
            report.cancelled = True
            break
        dest = plan[index]
        src = job.src
        size = job.size or _safe_size(src)
        if not dest:
            report.results.append(ItemResult(
                src=src, action=job.action, ok=False, stage="copy",
                error="缺少目标文件夹，无法复制",
            ))
            report.failed += 1
            report.done += 1
            continue
        # 8.3 短名 / junction / 符号链接别名下，源与目标可能是同一个文件：
        # 这种「自覆盖」必须直接拒绝，否则会把唯一副本写坏再删掉。
        dest_dir = Path(dest).parent
        try:
            if dest_dir.exists() and _same_file(src, dest):
                report.results.append(ItemResult(
                    src=src, action=job.action, ok=False, stage="copy",
                    dest=dest,
                    error="源文件与目标文件是同一个文件（可能是短名或链接别名），已跳过以免自覆盖",
                ))
                report.failed += 1
                report.done += 1
                continue
        except OSError:
            pass
        try:
            dest_dir.mkdir(parents=True, exist_ok=True)
            dest, copied = _copy_one_with_progress(
                src, dest, on_progress, "copy", index, total,
                bytes_done, report.bytes_total, cancel,
            )
        except _Cancelled:
            report.cancelled = True
            break
        except OSError as exc:
            report.results.append(ItemResult(
                src=src, action=job.action, ok=False, stage="copy",
                dest=dest, error=_describe_oserror(exc, src),
                bytes=0,
            ))
            report.failed += 1
            report.done += 1
            _report_progress(on_progress, "copy", report.done, total, src,
                             bytes_done, report.bytes_total)
            continue
        except Exception as exc:  # 其它异常不中断整批
            report.results.append(ItemResult(
                src=src, action=job.action, ok=False, stage="copy",
                dest=dest, error=f"复制失败：{exc}",
            ))
            report.failed += 1
            report.done += 1
            continue
        report.results.append(ItemResult(
            src=src, action=job.action, ok=True, stage="",
            dest=dest, bytes=copied,
        ))
        # 记录复制完成瞬间的源文件快照，删除阶段据此确认源没被改过
        snap = _stat_snapshot(src)
        if snap is not None:
            report.snapshots[_norm_key(src)] = snap
        bytes_done += copied
        report.bytes_done = bytes_done
        report.done += 1
        _report_progress(on_progress, "copy", report.done, total, src,
                         bytes_done, report.bytes_total)

    return report


# ---------------------------------------------------------------- 阶段二：校验


def run_verify_stage(
    results: Iterable[ItemResult],
    sample_ratio: float = 0.2,
    min_samples: int = 3,
    max_samples: int = 20,
    on_progress: Callable[[str, int, int, str, int, int], None] | None = None,
    cancel: threading.Event | None = None,
) -> StageReport:
    """阶段二：全量校验复制结果（不再抽样）。

    ``sample_ratio``/``min_samples``/``max_samples`` 仅为兼容旧调用保留，已不生效：
    以前最多抽 20 个，却会删除全部源文件，没抽中的坏数据也会连带删源。现在每个
    复制产物都要逐字节哈希比对，一个不通过就不允许删对应的源文件。
    """
    del sample_ratio, min_samples, max_samples
    candidates = [r for r in results if r.ok and r.dest]
    total = len(candidates)
    report = StageReport(stage="verify", total=total)

    if total == 0:
        report.done = 0
        return report

    picked = list(candidates)

    report.total = len(picked)
    bytes_total = 0
    for item in picked:
        bytes_total += item.bytes or _safe_size(item.src)
    report.bytes_total = bytes_total

    bytes_done = 0
    for index, item in enumerate(picked):
        if _cancelled(cancel):
            report.cancelled = True
            break
        error = ""
        ok = True
        src_path = item.src
        dest_path = item.dest
        try:
            if not os.path.exists(src_path):
                ok = False
                error = "校验失败：源文件已不存在（已保留复制出的目标文件）"
            else:
                try:
                    src_size = os.path.getsize(src_path)
                    src_fp = _fingerprint(src_path, src_size, cancel)
                except OSError as exc:
                    ok = False
                    error = f"校验失败：源文件无法读取（已保留复制出的目标文件）——{_describe_oserror(exc, src_path)}"
                else:
                    if not dest_path or not os.path.exists(dest_path):
                        ok = False
                        error = "校验失败：复制文件不存在"
                    else:
                        try:
                            dst_size = os.path.getsize(dest_path)
                            dst_fp = _fingerprint(dest_path, dst_size, cancel)
                        except OSError:
                            ok = False
                            error = "校验失败：复制文件无法读取"
                        else:
                            if src_size != dst_size:
                                ok = False
                                error = "校验失败：源文件与复制文件不一致（大小不同）"
                            elif src_fp != dst_fp:
                                ok = False
                                error = "校验失败：源文件与复制文件不一致"
        except _Cancelled:
            report.cancelled = True
            break
        except Exception as exc:
            ok = False
            error = f"校验失败：{exc}"

        if not ok:
            # 任一端都可能已被替换，不能通过路径判断哪份可丢弃。
            report.results.append(ItemResult(
                src=item.src, action=item.action, ok=False, stage="verify",
                dest=item.dest, error=error, bytes=item.bytes,
            ))
            report.failed += 1
        else:
            report.results.append(ItemResult(
                src=item.src, action=item.action, ok=True, stage="",
                dest=item.dest, bytes=item.bytes, fingerprint=dst_fp,
            ))
        report.done += 1
        bytes_done += item.bytes
        report.bytes_done = bytes_done
        _report_progress(on_progress, "verify", report.done, report.total,
                         item.src, bytes_done, report.bytes_total)

    return report


# ---------------------------------------------------------------- 阶段三：删除


def run_delete_stage(
    items: Iterable[tuple[str, str]],
    on_progress: Callable[[str, int, int, str, int, int], None] | None = None,
    cancel: threading.Event | None = None,
    prefer_recycle_bin: bool = True,
    recycle_bin_max_bytes: int = LARGE_FILE_BYTES,
    snapshots: dict[str, tuple[int, int]] | None = None,
    guards: dict[str, DeleteGuard] | None = None,
) -> StageReport:
    """阶段三：删除文件。items 为 (路径, 原因)。

    prefer_recycle_bin 为 True 时优先移入回收站；但单个文件大小严格大于
    recycle_bin_max_bytes（默认 LARGE_FILE_BYTES，即 1280MB）时跳过回收站，
    直接 os.remove 永久删除；等于或小于该阈值仍走回收站。
    **未安装 send2trash（ImportError）时保留原文件并 ok=False 报错，绝不静默
    永久删除**；单个文件删不掉（占用 / 权限 / 跨盘等）时同样保留原文件。
    无论走哪条路径，删除失败一律 ok=False 并给出中文原因。

    snapshots 传入复制阶段的 ``StageReport.snapshots``：删除前复核源文件的
    (大小, mtime_ns)，与复制完成时不一致说明源文件在复制后被改写，此时跳过
    删除并报错，避免把新内容删掉而目标目录只剩旧版本。
    guards 为本批核对时冻结的源文件状态及移动副本凭据，按源路径索引。
    传入后任何缺失或不匹配都必须跳过，删除方式只取决于核对时的大小。
    """
    snapshot_map = snapshots or {}
    item_list = list(items)
    total = len(item_list)
    report = StageReport(stage="delete", total=total)
    bytes_total = 0
    for path, _reason in item_list:
        bytes_total += _safe_size(path)
    report.bytes_total = bytes_total

    bytes_done = 0
    for index, (path, reason) in enumerate(item_list):
        if _cancelled(cancel):
            report.cancelled = True
            break
        size = _safe_size(path)
        if guards is None and not os.path.exists(path):
            # 幂等：已视为成功
            report.results.append(ItemResult(
                src=path, action="delete", ok=True, stage="", bytes=0,
                note=f"{reason}（文件已不存在，已跳过）",
            ))
            report.done += 1
            _report_progress(on_progress, "delete", report.done, total, path,
                             bytes_done, report.bytes_total)
            continue
        ok = True
        error = ""
        note = ""
        if guards is not None:
            guard = guards.get(path)
            if guard is None:
                error = "缺少核对时的文件信息，已跳过删除"
            else:
                size = guard.source.st_size
                try:
                    error = guard.check(path, cancel)
                except _Cancelled:
                    report.cancelled = True
                    break
            if _cancelled(cancel):
                report.cancelled = True
                break
        # 兼容仅传入复制阶段源文件快照的调用方。
        expected = snapshot_map.get(_norm_key(path))
        if not error and expected is not None:
            current = _stat_snapshot(path)
            if current != expected:
                error = "源文件在复制完成后被修改过，已跳过删除以保留最新内容"
        if error:
            ok = False
        elif prefer_recycle_bin and size <= recycle_bin_max_bytes:
            try:
                from send2trash import send2trash  # 延迟导入，未安装也不影响程序运行
                send2trash(path)
                note = "（已移入回收站）"
            except ImportError:
                # 没装回收站组件就别删：静默永久删除是不可接受的数据风险
                ok = False
                error = (
                    "未安装回收站组件（send2trash），为避免永久删除已保留原文件；"
                    "请先安装 send2trash 或手动确认后再删除"
                )
            except Exception as exc:
                # 单个文件删不掉（占用 / 权限 / 跨盘等）：保留原文件，绝不降级永久删除
                ok = False
                reason = _describe_oserror(exc, path) if isinstance(exc, OSError) else str(exc)
                error = f"无法移入回收站，已保留原文件：{reason}"
        else:
            # 文件过大（严格大于上限）或禁用回收站：直接永久删除
            try:
                os.remove(path)
                if prefer_recycle_bin and size > recycle_bin_max_bytes:
                    note = f"（文件超过回收站大小上限 {recycle_bin_max_bytes} 字节，已永久删除）"
            except OSError as ose:
                ok = False
                error = f"删除失败：{_describe_oserror(ose, path)}"

        report.results.append(ItemResult(
            src=path, action="delete", ok=ok,
            stage="" if ok else "delete",
            error=error,
            note=note,
            bytes=size,
        ))
        if not ok:
            report.failed += 1
        else:
            bytes_done += size
            report.bytes_done = bytes_done
        report.done += 1
        _report_progress(on_progress, "delete", report.done, total, path,
                         bytes_done, report.bytes_total)

    return report


# ---------------------------------------------------------------- 删除清单


def build_delete_list(
    copy_results: Iterable[ItemResult],
    delete_jobs: Iterable[Job],
    verify_report: StageReport | None = None,
    out_excluded: list[str] | None = None,
) -> list[tuple[str, str]]:
    """根据复制结果生成要删除的清单。

    参数：
        copy_results: 阶段一 run_copy_stage 的 results。
        delete_jobs:  原始任务清单，其中 action=="delete" 为用户"标记删除"项。
        verify_report: 可选，阶段二 run_verify_stage 的 StageReport。传入后，凡其
            results 中 ok is False 的 src 路径（按 os.path.normcase(os.path.abspath(path))
            归一化比较）一律不进入删除清单——这些文件复制虽成功但校验未通过、
            不可信的目标已被 verify 删除，再删源会造成数据丢失。命中时静默排除，
            不抛异常。注意：verify 只覆盖复制产物；delete_jobs 中"标记删除"的路径
            不会出现在 verify_report 里，因此不受影响、仍正常进入清单（不过度排除）。
        out_excluded: 可选出参列表。传入时，被排除的源路径（copy_results 中的原始
            src 形态）按排除顺序 append 进去，供调用方感知"发生过排除"；
            默认 None 时丢弃这些记录。

    返回：[(路径, 删除原因), ...]；原因取自 delete_jobs 的"标记删除"或 move 项的
        "收藏后删除原文件"，与 ItemResult.note 无关。
    """
    entries: list[tuple[str, str]] = []
    seen: set[str] = set()

    failed_srcs: set[str] = set()
    if verify_report is not None:
        for r in verify_report.results:
            if r.ok is False:
                failed_srcs.add(os.path.normcase(os.path.abspath(r.src)))

    def add(path: str, reason: str) -> None:
        key = os.path.normcase(os.path.abspath(path))
        if key in seen:
            return
        seen.add(key)
        entries.append((path, reason))

    for job in delete_jobs:
        if job.action == "delete":
            add(job.src, "标记删除")

    for res in copy_results:
        if res.action == "move" and res.ok:
            key = os.path.normcase(os.path.abspath(res.src))
            if key in failed_srcs:
                if out_excluded is not None:
                    out_excluded.append(res.src)
                continue
            add(res.src, "收藏后删除原文件")

    return entries
