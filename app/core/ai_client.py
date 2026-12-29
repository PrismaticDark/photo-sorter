"""AI 视觉审片客户端（OpenAI 兼容接口，厂商无关）。

设计要点
--------
* 只依赖标准库 + Pillow（RAW / HEIC 等格式自动回退到项目内置解码器）：不引入 requests / httpx。
* 图片在发送前自动按 EXIF 方向校正并压到 ``max_edge``（默认 1024）的 JPEG，控制体积与 token。
* 支持超时、重试（指数退避）与取消（``threading.Event``）。
* 兼容 OpenAI / 豆包方舟 / 通义千问 VL / Gemini OpenAI 兼容 / DeepSeek 等多种返回形态
  （字符串 content、分块列表 content、推理模型 reasoning_content、无 temperature 模型）。
* **API Key 全程打码**：任何异常信息、日志、返回消息都不含明文 Key。
"""

from __future__ import annotations

import base64
import io
import json
import re
import socket
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass
from pathlib import Path
from typing import Any


class _Cancelled(Exception):
    """内部：请求过程中收到取消信号。"""


class _SameHostRedirectHandler(urllib.request.HTTPRedirectHandler):
    """只跟随同主机、同协议的重定向。

    默认的 urllib 会把 ``Authorization: Bearer <Key>`` 原样带到重定向后的
    地址；服务端只要返回一个跨域 302，API Key 就泄露给了第三方。这里直接
    拒绝跨域重定向。
    """

    def redirect_request(self, req, fp, code, msg, headers, newurl):  # noqa: D102
        old = urllib.parse.urlsplit(getattr(req, "full_url", "") or "")
        new = urllib.parse.urlsplit(newurl or "")
        if ((new.scheme or "").lower() != (old.scheme or "").lower()
                or (new.hostname or "").lower() != (old.hostname or "").lower()):
            raise urllib.error.HTTPError(
                newurl, code,
                "已拒绝跨域重定向（防止 API Key 被转发到其他站点）", headers, fp)
        return super().redirect_request(req, fp, code, msg, headers, newurl)


_OPENER = urllib.request.build_opener(_SameHostRedirectHandler)


def _ensure_safe_url(url: str) -> None:
    """非本机地址必须走 HTTPS，避免 API Key 明文过网。"""
    parts = urllib.parse.urlsplit(str(url or "").strip())
    scheme = (parts.scheme or "").lower()
    host = (parts.hostname or "").lower()
    if scheme == "https":
        return
    if scheme == "http" and host in ("localhost", "127.0.0.1", "::1", "0.0.0.0"):
        return
    raise RuntimeError("出于安全考虑，API 地址必须使用 HTTPS（本机 localhost 除外）")


def _read_body(resp: Any, timeout: float,
               cancel: threading.Event | None) -> bytes:
    """分块读取响应体：支持取消、并按「总时限」而不是单次 socket 超时判超时。"""
    deadline = time.monotonic() + max(0.1, float(timeout))
    chunks: list[bytes] = []
    try:
        while True:
            if cancel is not None and cancel.is_set():
                raise _Cancelled()
            if time.monotonic() >= deadline:
                raise TimeoutError("请求超时")
            try:
                chunk = resp.read(65536)
            except (socket.timeout, TimeoutError):
                # 单次读超时：继续轮询，直到总时限用尽
                continue
            if not chunk:
                break
            chunks.append(chunk)
    finally:
        try:
            resp.close()
        except Exception:
            pass
    return b"".join(chunks)


def _sleep_with_cancel(seconds: float,
                       cancel: threading.Event | None) -> None:
    """可被取消打断的退避等待。"""
    if cancel is None:
        time.sleep(seconds)
        return
    if cancel.wait(max(0.0, float(seconds))):
        raise _Cancelled()


#: 三档结论
LEVELS = ("green", "blue", "red")

LEVEL_LABELS = {
    "green": "值得保留",
    "blue": "值得收藏",
    "red": "建议删除",
}

#: 默认系统提示词（用户可在「设置 → AI 审片」里修改）
DEFAULT_SYSTEM_PROMPT = (
    "你是一位专业摄影审片助手。请从摄影质量和实际使用价值两方面评估这张图片，"
    "给出是否保留的建议。\n"
    "判断维度：是否存在明确主体；主体是否清晰（失焦/模糊）；是否严重过曝或欠曝；"
    "曝光是否合理、主体细节是否保留；如有人物是否闭眼、表情是否自然；"
    "构图是否有明显问题；是否有独特的瞬间或纪念意义。\n"
    "注意：夜景本身较暗不等于欠曝；艺术性虚化不等于失焦；"
    "不要把所有不完美的照片都判为废片，应结合拍摄目的判断。\n"
    "只输出 JSON，不要输出任何额外文字，格式："
    '{"level":"green|blue|red","reason":"具体理由"}\n'
    "green=值得保留（整体质量合格，有正常使用或交付价值）；"
    "blue=值得收藏（摄影价值高：表情自然、构图优秀、光影出色、主体突出或独特瞬间）；"
    "red=建议删除（严重失焦、主体缺失、严重曝光错误、人物闭眼且无其他保留价值）。"
)


def mask_key(key: object) -> str:
    """API Key 打码：只保留前 4 位与后 2 位，中间用 * 代替。"""
    text = str(key or "")
    if not text:
        return ""
    if len(text) <= 8:
        return "*" * len(text)
    return text[:4] + "*" * max(4, len(text) - 6) + text[-2:]


def _redact(text: str, api_key: str) -> str:
    """把文本里出现的 API Key 打码（含被截断后残留的前缀/后缀碎片）。"""
    raw = str(text or "")
    key = str(api_key or "")
    if not raw or not key:
        return raw
    out = raw.replace(key, mask_key(key))
    if len(key) >= 12:
        # 错误文本常被截断，Key 只剩半截；整串替换匹配不到，这里按前后缀再兜一次
        head = re.escape(key[:12])
        tail = re.escape(key[-8:])
        out = re.sub(head + r"[A-Za-z0-9_\-]*", mask_key(key), out)
        out = re.sub(r"[A-Za-z0-9_\-]*" + tail, mask_key(key), out)
    return out


@dataclass
class AiConfig:
    """一套 AI 服务配置。"""

    id: str = "default"
    name: str = "默认配置"
    provider: str = ""
    base_url: str = ""
    api_key: str = ""
    model: str = ""
    system_prompt: str = DEFAULT_SYSTEM_PROMPT

    def to_dict(self) -> dict[str, Any]:
        return {
            "id": self.id,
            "name": self.name,
            "provider": self.provider,
            "base_url": self.base_url,
            "api_key": self.api_key,
            "model": self.model,
            "system_prompt": self.system_prompt,
        }

    @classmethod
    def from_dict(cls, data: dict[str, Any]) -> "AiConfig":
        return cls(
            id=str(data.get("id", "default")),
            name=str(data.get("name", "默认配置")),
            provider=str(data.get("provider", "")),
            base_url=str(data.get("base_url", "")),
            api_key=str(data.get("api_key", "")),
            model=str(data.get("model", "")),
            system_prompt=str(data.get("system_prompt", DEFAULT_SYSTEM_PROMPT)),
        )

    def endpoint(self) -> str:
        """归一化请求地址：自动补 /chat/completions。"""
        url = str(self.base_url or "").strip().rstrip("/")
        if not url:
            return ""
        if url.endswith("/chat/completions"):
            return url
        return url + "/chat/completions"


def _pil_to_jpeg_data_uri(im: Any, max_edge: int, quality: int) -> str:
    from PIL import Image

    im = im.convert("RGB")
    w, h = im.size
    longest = max(w, h)
    if longest > max_edge and max_edge > 0:
        if w >= h:
            nw, nh = max_edge, max(1, int(round(h * max_edge / w)))
        else:
            nh, nw = max_edge, max(1, int(round(w * max_edge / h)))
        im = im.resize((nw, nh), getattr(Image, "Resampling", Image).LANCZOS)
    buf = io.BytesIO()
    im.save(buf, "JPEG", quality=quality, optimize=True)
    b64 = base64.b64encode(buf.getvalue()).decode("ascii")
    return "data:image/jpeg;base64," + b64


def encode_image_data_uri(path: str | Path, max_edge: int = 1024,
                          quality: int = 82) -> str:
    """把图片（含常见格式、RAW、HEIC）读成 JPEG data URI（发送用）。失败抛异常。"""
    from PIL import Image, ImageOps

    p = Path(path)
    pil_err: Exception | None = None

    # 1) 优先用 Pillow 读取（自动按 EXIF 方向校正）
    try:
        with Image.open(str(p)) as im:
            im = ImageOps.exif_transpose(im)
            return _pil_to_jpeg_data_uri(im, max_edge=max_edge, quality=quality)
    except Exception as exc:  # noqa: BLE001
        pil_err = exc

    # 2) 回退到 photo_analysis.load_preview（支持 RAW 内嵌预览 / rawpy）
    try:
        from app.core.photo_analysis import load_preview

        arr = load_preview(p, max_edge=max_edge)
        if arr is not None:
            im = Image.fromarray(arr)
            return _pil_to_jpeg_data_uri(im, max_edge=max_edge, quality=quality)
    except Exception:
        pass

    # 3) 再回退到通用 decoder.decode_image（QImage -> JPEG bytes）
    try:
        from PySide6.QtCore import QBuffer, QIODevice
        from app.core.decoder import decode_image

        qimg = decode_image(str(p), max_edge=max_edge)
        if qimg is not None and not qimg.isNull():
            qbuf = QBuffer()
            qbuf.open(QIODevice.OpenModeFlag.WriteOnly)
            if qimg.save(qbuf, "JPG", quality):
                data = bytes(qbuf.data())
                if data:
                    b64 = base64.b64encode(data).decode("ascii")
                    return "data:image/jpeg;base64," + b64
    except Exception:
        pass

    raise RuntimeError("图片解码失败（%s）" % (pil_err or p.name))


def _extract_message_text(message: Any) -> str:
    """兼容字符串、多模态分块列表以及推理模型 reasoning_content。"""
    if not isinstance(message, dict):
        return str(message or "")
    content = message.get("content", "")
    text = ""
    if isinstance(content, str):
        text = content.strip()
    elif isinstance(content, list):
        parts: list[str] = []
        for block in content:
            if isinstance(block, str):
                parts.append(block)
            elif isinstance(block, dict):
                t = block.get("text") or block.get("content") or ""
                if isinstance(t, str) and t.strip():
                    parts.append(t)
        text = "\n".join(parts).strip()
    if not text:
        reasoning = message.get("reasoning_content") or message.get("reasoning") or ""
        if isinstance(reasoning, str):
            text = reasoning.strip()
    return text


def parse_level_reason(content: object) -> tuple[str, str]:
    """从模型返回文本解析 (level, reason)。解析失败时给出保守结论。"""
    text = str(content or "").strip()
    if not text:
        return "green", "模型未返回内容，已按「值得保留」处理。"
    fence = re.search(r"```(?:json)?\s*(.*?)```", text, re.S | re.I)
    raw = fence.group(1).strip() if fence else text
    candidates = [raw]
    brace = re.search(r"\{.*\}", raw, re.S)
    if brace:
        candidates.append(brace.group(0))
    for cand in candidates:
        try:
            obj = json.loads(cand)
        except Exception:
            continue
        if not isinstance(obj, dict):
            continue
        level = str(obj.get("level", "")).strip().lower()
        reason = str(obj.get("reason", "")).strip()
        if level not in LEVELS:
            continue
        if not reason:
            reason = LEVEL_LABELS.get(level, "")
        return level, reason
    low = text.lower()
    # 兜底只能靠关键词，但必须处理否定句：
    # 「这张照片很好，不建议删除」以前会被判成 red，完全反了。
    negation = ("不", "没", "无", "别", "非", "勿", "not ", "no ")

    def _negated(pos: int) -> bool:
        prefix = low[max(0, pos - 6):pos]
        return any(n in prefix for n in negation)

    for level, words in (
        ("red", ("建议删除", "严重失焦", "严重过曝", "严重欠曝", "主体缺失")),
        ("blue", ("值得收藏",)),
        ("green", ("值得保留",)),
    ):
        for word in words:
            idx = low.find(word)
            while idx != -1:
                if not _negated(idx):
                    return level, text[:200]
                idx = low.find(word, idx + 1)

    # 只在出现明确的 level 字段字面量时才采信，避免把解释性文字里的词当结论
    for level in LEVELS:
        if re.search(r'"\s*level\s*"\s*:\s*"%s"' % level, low):
            return level, text[:200]
    return "green", text[:200]



def friendly_error_hint(raw_error: str) -> str:
    """把常见接口报错补充成一眼能看懂的中文修复提示。"""
    text = str(raw_error or "").strip()
    low = text.lower()
    if any(k in low for k in (
        "unsupported model", "model_not_found", "model not found",
        "does not exist", "invalid model", "unknown model",
    )):
        if "拉取模型" not in text:
            return text + "（该接口不支持此模型名，请到「设置 → AI 审片」点「拉取模型」选择）"
    elif any(k in low for k in ("invalid_api_key", "incorrect api key", "http 401", "unauthorized")):
        if "API Key" not in text:
            return text + "（API Key 无效或无权限，请检查设置）"
    elif any(k in low for k in ("image_url", "multimodal", "does not support image", "vision")):
        if "视觉" not in text:
            return text + "（该模型不支持图片输入，请换用支持视觉/多模态的模型）"
    return text


def is_fatal_config_error(raw_error: str) -> bool:
    """判断是否是模型名/密钥/额度等全局错误（继续发后续图片也必失败）。"""
    low = str(raw_error or "").lower()
    return any(k in low for k in (
        "unsupported model", "model_not_found", "model not found",
        "invalid_api_key", "incorrect api key", "http 401", "http 403",
        "does not support image",
        "必须使用 https", "must use https",
        "insufficient_quota", "exceeded your current quota", "quota exceeded",
        "billing", "account deactivated", "permission denied",
        "余额不足", "欠费",
    ))


def fetch_models(config: AiConfig, timeout: float = 15.0) -> list[str]:
    """调用 GET {base_url}/models 拉取接口支持的模型 ID 列表。失败抛 RuntimeError。"""
    api_key = str(config.api_key or "").strip()
    base = str(config.base_url or "").strip().rstrip("/")
    if not api_key:
        raise RuntimeError("尚未填写 API Key")
    if not base:
        raise RuntimeError("尚未填写 API Base URL")
    if base.endswith("/chat/completions"):
        base = base[: -len("/chat/completions")].rstrip("/")
    url = base + "/models"
    _ensure_safe_url(url)
    req = urllib.request.Request(
        url,
        headers={
            "Authorization": "Bearer " + api_key,
            "User-Agent": "PhotoSorter/2.1.0",
        },
        method="GET",
    )
    try:
        resp = _OPENER.open(req, timeout=min(10.0, max(1.0, float(timeout))))
        raw = _read_body(resp, timeout, None)
    except urllib.error.HTTPError as exc:
        detail = ""
        try:
            detail = exc.read().decode("utf-8", "replace")[:200]
        except Exception:
            pass
        raise RuntimeError(_redact(
            "HTTP %s %s" % (exc.code, detail or exc.reason), api_key)) from exc
    except urllib.error.URLError as exc:
        raise RuntimeError(_redact(
            "网络错误：%s" % (getattr(exc, "reason", exc)), api_key)) from exc
    except Exception as exc:  # noqa: BLE001
        raise RuntimeError(_redact("拉取模型失败：%s" % exc, api_key)) from exc

    try:
        obj = json.loads(raw.decode("utf-8", "replace"))
    except Exception as exc:
        raise RuntimeError("模型列表返回不是合法 JSON") from exc

    items = []
    if isinstance(obj, dict):
        if isinstance(obj.get("data"), list):
            items = obj["data"]
        elif isinstance(obj.get("models"), list):
            items = obj["models"]
    elif isinstance(obj, list):
        items = obj

    seen: set[str] = set()
    models: list[str] = []
    for it in items:
        mid = ""
        if isinstance(it, str):
            mid = it.strip()
        elif isinstance(it, dict):
            mid = str(it.get("id") or it.get("name") or "").strip()
        if mid and mid not in seen:
            seen.add(mid)
            models.append(mid)
    return models


def analyze_image(
    config: AiConfig,
    path: str | Path,
    *,
    max_edge: int = 1024,
    timeout: float = 60.0,
    retries: int = 2,
    cancel: threading.Event | None = None,
) -> tuple[str, str]:
    """调用视觉模型分析一张图，返回 (level, reason)。

    失败抛 :class:`RuntimeError`（消息不含 API Key）。
    """
    api_key = str(config.api_key or "").strip()
    model = str(config.model or "").strip()
    if not api_key:
        raise RuntimeError("尚未填写 API Key")
    endpoint = config.endpoint()
    if not endpoint:
        raise RuntimeError("尚未填写 API Base URL")
    # 先校验协议再解码图片：非 HTTPS 地址直接失败，不再白白压缩一遍图片
    _ensure_safe_url(endpoint)
    if not model:
        raise RuntimeError("尚未填写模型名称")
    if not Path(path).exists():
        raise RuntimeError("文件不存在")

    uri = encode_image_data_uri(path, max_edge=max_edge)
    messages = [
        {"role": "system", "content": config.system_prompt or DEFAULT_SYSTEM_PROMPT},
        {
            "role": "user",
            "content": [
                {"type": "text", "text": "请审片并只返回 JSON。"},
                {"type": "image_url", "image_url": {"url": uri}},
            ],
        },
    ]

    use_temperature = True
    last_error = "未知错误"
    for attempt in range(max(1, int(retries)) + 1):
        if cancel is not None and cancel.is_set():
            raise RuntimeError("已取消")
        payload: dict[str, Any] = {
            "model": model,
            "messages": messages,
            "max_tokens": 1200,
        }
        if use_temperature:
            payload["temperature"] = 0.2
        body = json.dumps(payload).encode("utf-8")
        req = urllib.request.Request(
            endpoint,
            data=body,
            headers={
                "Authorization": "Bearer " + api_key,
                "Content-Type": "application/json",
                "User-Agent": "PhotoSorter/2.1.0",
            },
            method="POST",
        )
        try:
            # 连接阶段用较短超时，随后由 _read_body 按「总时限」控制，
            # 并在读取间隙检查取消信号，取消能真正打断在途请求。
            resp = _OPENER.open(req, timeout=min(10.0, max(1.0, float(timeout))))
            raw = _read_body(resp, timeout, cancel)
            text = raw.decode("utf-8", "replace")
            try:
                obj = json.loads(text)
            except Exception:
                last_error = "模型返回不是合法 JSON"
                continue
            choices = obj.get("choices") if isinstance(obj, dict) else None
            if not choices:
                err_obj = obj.get("error") if isinstance(obj, dict) else None
                if isinstance(err_obj, dict) and err_obj.get("message"):
                    err_msg = _redact(str(err_obj["message"]), api_key)[:200]
                    last_error = friendly_error_hint(err_msg)
                    # HTTP 200 但响应体里带 error（如余额不足 / 账号被停用）：
                    # 属于全局错误，继续重试 / 发后续图片没有意义，直接失败
                    if is_fatal_config_error(err_msg):
                        break
                else:
                    last_error = "模型返回里没有 choices"
                continue
            message = choices[0].get("message", {}) if isinstance(choices[0], dict) else {}
            content = _extract_message_text(message)
            level, reason = parse_level_reason(content)
            return level, reason
        except _Cancelled:
            raise RuntimeError("已取消") from None
        except urllib.error.HTTPError as exc:
            detail = ""
            try:
                detail = exc.read().decode("utf-8", "replace")
            except Exception:
                pass
            safe_detail = _redact(detail or str(exc.reason or ""), api_key)[:200]
            # 注意：必须先核验内容是否含 temperature 再当作参数错误处理
            if exc.code == 400 and use_temperature and "temperature" in safe_detail.lower():
                use_temperature = False
                continue
            last_error = friendly_error_hint(f"HTTP {exc.code} {safe_detail}")
            # 400/401/403/404/422 属于参数/鉴权/模型名错误，重试无意义，直接快速失败
            if exc.code in (400, 401, 403, 404, 422):
                raise RuntimeError(last_error) from exc
        except urllib.error.URLError as exc:
            last_error = _redact(
                "网络错误：%s" % (getattr(exc, "reason", exc)), api_key)
        except TimeoutError:
            last_error = "请求超时"
        except Exception as exc:  # noqa: BLE001
            last_error = _redact("请求异常：%s" % exc, api_key)
        if cancel is not None and cancel.is_set():
            raise RuntimeError("已取消")
        if attempt < retries:
            try:
                _sleep_with_cancel(min(2.0, 0.8 * (2 ** attempt)), cancel)
            except _Cancelled:
                raise RuntimeError("已取消") from None
    raise RuntimeError(last_error)
