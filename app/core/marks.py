"""收藏标记状态编解码（唯一权威实现）。

标记状态字符串约定
------------------
* ``""``            无标记
* ``"delete"``      待删除
* ``"fav:<分类 id>"`` 收藏到某个自定义分类（动态绑定名称 / 快捷键 / 文件夹）

历史兼容
--------
旧版使用 ``"fav0"`` .. ``"fav9"`` 表示「收藏 N」。本模块把它们解析为
分类 id ``"legacy0"`` .. ``"legacy9"``，配合 config 的旧配置迁移，
让升级前已打好的收藏标记不会失效。

所有消费方（MediaModel / ViewerBridge / ProcessBridge / QML 逻辑）都应通过
本模块的 ``parse_fav`` / ``is_fav`` 判断，不要再各自解析前缀。
"""

from __future__ import annotations

#: 收藏状态前缀
FAV_PREFIX = "fav:"


def encode_fav(category_id: str | int) -> str:
    """把分类 id 编码成标记状态字符串。"""
    if category_id is None or isinstance(category_id, bool):
        return ""
    text = str(category_id).strip()
    if not text:
        return ""
    return FAV_PREFIX + text


def parse_fav(state: object) -> str | None:
    """从标记状态解析出收藏分类 id；不是收藏标记时返回 None。

    支持新格式 ``fav:<id>`` 与旧格式 ``fav0`` .. ``fav9``。
    """
    if not isinstance(state, str):
        return None
    text = state.strip()
    if not text:
        return None
    if text.startswith(FAV_PREFIX):
        cid = text[len(FAV_PREFIX):].strip()
        return cid or None
    if text.startswith("fav") and text[3:].isdigit():
        # 旧格式：fav0 -> legacy0
        return "legacy" + text[3:]
    return None


def is_fav(state: object) -> bool:
    """标记状态是否为「收藏」语义。"""
    return parse_fav(state) is not None


def favorite_is_move(state: object, category_mode: str) -> bool:
    """该收藏标记最终是「移动」还是「复制」语义。

    category_mode 由 config 的分类定义提供（``move`` / ``copy``）。
    """
    return str(category_mode or "move").strip().lower() != "copy"
