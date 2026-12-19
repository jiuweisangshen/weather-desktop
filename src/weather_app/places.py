# -*- coding: utf-8 -*-
"""地名多语言 + 中国行政区划（省 / 市 / 区县）。

数据文件：assets/data/regions.json（由 build/build_regions.py 生成）
  · provinces[].{zh,tw,en}.cities[].{zh,tw,en}.areas[].{zh,tw,en}
  · names：中文地名 → [繁体, 英文]，含去掉行政后缀的短名（东城区 / 东城）
运行时零依赖：pypinyin / opencc 只在构建期用。
"""
import io
import json
import os
import threading

from . import config, i18n

_LOCK = threading.Lock()
_CACHE = None
_INDEX = None     # 归一化后的中文名 → (繁体, 英文)
_SUFFIXES = ("特别行政区", "自治区", "自治州", "自治县", "地区", "盟", "省", "市", "区", "县", "旗")


def _path() -> str:
    return os.path.join(config.assets_dir(), "data", "regions.json")


def _strip(name: str) -> str:
    for suf in _SUFFIXES:
        if name.endswith(suf) and len(name) > len(suf):
            return name[: -len(suf)]
    return name


def load() -> dict:
    """读一次，之后走内存。文件缺失时返回空壳，界面仍可用。"""
    global _CACHE, _INDEX
    if _CACHE is not None:
        return _CACHE
    with _LOCK:
        if _CACHE is None:
            try:
                data = json.load(io.open(_path(), encoding="utf-8"))
            except Exception:  # noqa: BLE001
                data = {"country": {"zh": "中国", "tw": "中國", "en": "China"},
                        "provinces": [], "names": {}}
            index = {}
            for zh, pair in (data.get("names") or {}).items():
                try:
                    index[zh] = (pair[0], pair[1])
                except Exception:  # noqa: BLE001
                    continue
            for zh, pair in list(index.items()):
                base = _strip(zh)
                if base and base not in index:
                    index[base] = pair
            _CACHE, _INDEX = data, index
    return _CACHE


def _one(name: str, lang: str) -> str:
    name = (name or "").strip()
    if not name:
        return name
    load()
    index = _INDEX or {}
    pair = index.get(name)
    if pair is None:
        pair = index.get(_strip(name))
    if pair is None:
        # 有的地名带“新城区/开发区”之类的前缀差异，退化到包含匹配
        for key, val in index.items():
            if len(key) >= 2 and key in name:
                pair = val
                break
    if pair is None:
        return name
    return pair[1] if lang == i18n.EN else pair[0]


def localize_name(text):
    """把中文地名（可能含“A · B”复合串）换成当前语言；中文界面原样返回。"""
    if not text:
        return text
    lang = i18n.current_language()
    if lang == i18n.ZH_CN:
        load()
        return text
    load()
    parts = str(text).split(" · ")
    return " · ".join(_one(p, lang) for p in parts)


def regions_json() -> str:
    """给地区选择器用的三级数据（带 zh/tw/en 三套名字）。"""
    data = load()
    payload = {"country": data.get("country"), "provinces": data.get("provinces") or []}
    return json.dumps(payload, ensure_ascii=False, separators=(",", ":"))


# ---------- 选择器 → 定位 ----------
_SHELL = {"市辖区", "县", "市", "省", "省直辖县级行政区划", "自治区直辖县级行政区划"}


def _find(prov: str, city: str):
    data = load()
    for p in data.get("provinces") or []:
        if p.get("zh") != prov:
            continue
        for c in p.get("cities") or []:
            if c.get("zh") == city:
                return p, c
        return p, None
    return None, None


def resolve_region(prov: str, city: str, area: str):
    """把选择器的三级中文名换成天气接口要的 loc。

    坐标来自构建期写入 regions.json 的市级坐标（离线、零网络）。
    市没有坐标时退回在线解析该市；仍失败返回 None（界面提示无法定位）。
    区县沿用所属市的坐标——天气格点本身就在十几公里量级，区县级精度足够。
    """
    prov = (prov or "").strip()
    city = (city or "").strip()
    area = (area or "").strip()
    if not prov:
        return None

    p, c = _find(prov, city)
    lat = lon = None
    if c:
        lat, lon = c.get("lat"), c.get("lon")

    # 省级市名（直辖市/省直辖壳）不参与显示
    city_name = "" if (not city or city in _SHELL or city == prov) else city
    admin = city_name or prov

    if lat is None or lon is None:
        from . import geo  # 局部导入，避免启动时就拉起 geo

        # 这个市构建期没查到坐标：按“市 → 去后缀 → 省 → 省去后缀”逐级在线试
        cands = []
        for c in (city_name, _strip(city_name) if city_name else "", prov, _strip(prov)):
            if c and c not in cands:
                cands.append(c)
        g = None
        for cand in cands:
            try:
                g = geo.geocode(cand)
            except Exception:  # noqa: BLE001
                g = None
            if g:
                break
        if not g:
            return None
        lat, lon = g["lat"], g["lon"]
        admin = admin or g.get("admin") or prov
        city_name = city_name or (g.get("name") or "")

    return {
        "name": area or city_name or prov,
        "admin": admin,
        "country": "中国",
        "lat": float(lat),
        "lon": float(lon),
        "loc_source": "region",
        "auto": False,
    }

