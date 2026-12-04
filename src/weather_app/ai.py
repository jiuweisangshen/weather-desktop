# -*- coding: utf-8 -*-
"""AI 天气建议：OpenAI 兼容接口、提示词打包、响应清洗。

安全约束：
- API Key 只用于 HTTP Authorization 头，绝不写日志、不回传 QML；
- 所有错误文案都会把 Key 替换成 ***，避免供应商回显导致泄露；
- 提示词只使用应用已经聚合好的天气数据，不启用模型联网搜索。
"""
from __future__ import annotations

import ipaddress
import json
import re
from urllib.parse import urlsplit

import requests

from . import i18n

DEFAULT_BASE_URL = "https://open.bigmodel.cn/api/paas/v4"
DEFAULT_MODEL = "glm-4.7-flash"
DEFAULT_TIMEOUT_SEC = 60
DEFAULT_TEMPERATURE = 0.4
DEFAULT_MAX_TOKENS = 600

_LOCAL_HOSTS = frozenset({"localhost", "127.0.0.1", "::1", "0.0.0.0"})


class AIError(RuntimeError):
    """可安全展示给用户的 AI 配置/请求错误。"""


def _text(value, limit: int = 200) -> str:
    s = str(value or "").strip()
    return s[:limit]


def normalize_base_url(value) -> str:
    """规范化接口地址：补协议、去尾部斜杠；拒绝非 http(s) 与内嵌凭据。"""
    s = _text(value, 600)
    if not s:
        return ""
    if "://" not in s:
        low = s.lower()
        if low.startswith(("localhost", "127.", "0.0.0.0", "[::1]")):
            s = "http://" + s
        else:
            s = "https://" + s
    try:
        parts = urlsplit(s)
    except ValueError:
        return ""
    if parts.scheme.lower() not in ("http", "https") or not parts.netloc:
        return ""
    if parts.username or parts.password:
        return ""
    return s.rstrip("/")


def split_url_port(value, fallback_port: int = 443) -> tuple[str, int]:
    """把地址中的显式端口拆出来，返回（不含端口地址, 端口）。

    设置页把“接口地址”和“端口”分开显示；保存时统一写入 ai_base_url/ai_port。
    用户直接粘贴带端口的地址也不会被端口字段覆盖。
    """
    base = normalize_base_url(value)
    if not base:
        return "", int(fallback_port or 443)
    try:
        parts = urlsplit(base)
        port = parts.port
    except ValueError:
        return base, int(fallback_port or 443)
    if port is None:
        return base, int(fallback_port or 443)
    host = parts.hostname or ""
    if ":" in host and not host.startswith("["):
        host = "[" + host + "]"
    netloc = host
    if parts.username or parts.password:
        return "", int(fallback_port or 443)
    rebuilt = parts._replace(netloc=netloc)
    return rebuilt.geturl().rstrip("/"), int(port)


def _is_local(base_url: str) -> bool:
    try:
        host = (urlsplit(base_url).hostname or "").strip().lower()
    except ValueError:
        return False
    if host in _LOCAL_HOSTS:
        return True
    try:
        return ipaddress.ip_address(host).is_loopback
    except ValueError:
        return False


def _port(value, fallback: int = 443) -> int:
    try:
        p = int(value)
    except (TypeError, ValueError):
        p = int(fallback or 443)
    return max(1, min(65535, p))


def _endpoint(cfg: dict) -> str:
    base = normalize_base_url(cfg.get("ai_base_url"))
    if not base:
        raise AIError(i18n.tr("请填写 AI 接口地址"))
    try:
        parts = urlsplit(base)
        if parts.username or parts.password:
            raise AIError(i18n.tr("接口地址不能包含用户名或密码"))
        host = parts.hostname or ""
        port = parts.port
    except ValueError:
        raise AIError(i18n.tr("AI 接口地址格式不正确"))
    if not host:
        raise AIError(i18n.tr("AI 接口地址格式不正确"))

    chosen_port = _port(cfg.get("ai_port"), 443)
    if port is None:
        port = chosen_port
    default_port = 443 if parts.scheme.lower() == "https" else 80
    if port and port != default_port:
        if ":" in host and not host.startswith("["):
            host = "[" + host + "]"
        netloc = "%s:%d" % (host, port)
    else:
        netloc = host
    path = parts.path.rstrip("/")
    if not path.endswith("/chat/completions"):
        path += "/chat/completions"
    rebuilt = parts._replace(netloc=netloc, path=path, query="", fragment="")
    return rebuilt.geturl()


def _api_key(cfg: dict) -> str:
    return str(cfg.get("ai_api_key") or "").strip()


def is_configured(cfg: dict) -> bool:
    """是否具备发起请求的条件。本地 OpenAI 兼容服务允许不填 Key。"""
    if not bool(cfg.get("ai_enabled", True)):
        return False
    base = normalize_base_url(cfg.get("ai_base_url"))
    model = _text(cfg.get("ai_model"), 120)
    if not base or not model:
        return False
    return bool(_api_key(cfg)) or _is_local(base)


def _safe_message(message: str, key: str) -> str:
    s = str(message or "")
    if key:
        s = s.replace(key, "***")
    return s[:360]


def _error_from_http(exc: requests.HTTPError, key: str) -> str:
    resp = getattr(exc, "response", None)
    code = int(getattr(resp, "status_code", 0) or 0)
    detail = ""
    try:
        data = resp.json() if resp is not None else {}
        if isinstance(data, dict):
            err = data.get("error")
            if isinstance(err, dict):
                detail = str(err.get("message") or "")
            elif isinstance(err, str):
                detail = err
            if not detail:
                detail = str(data.get("message") or "")
    except Exception:  # noqa: BLE001
        try:
            detail = str(resp.text or "") if resp is not None else ""
        except Exception:  # noqa: BLE001
            detail = ""
    detail = _safe_message(" ".join(detail.split()), key)
    if len(detail) > 140:
        detail = detail[:140] + "…"
    hints = {
        400: i18n.tr("请求格式不被接口接受（HTTP 400）"),
        401: i18n.tr("API Key 无效或未授权（HTTP 401）"),
        403: i18n.tr("API Key 无权访问该模型（HTTP 403）"),
        404: i18n.tr("接口地址或模型不存在（HTTP 404）"),
        408: i18n.tr("AI 服务响应超时（HTTP 408）"),
        429: i18n.tr("请求过于频繁或额度不足（HTTP 429）"),
        500: i18n.tr("AI 服务内部错误（HTTP 500）"),
        502: i18n.tr("AI 服务网关错误（HTTP 502）"),
        503: i18n.tr("AI 服务暂时不可用（HTTP 503）"),
        504: i18n.tr("AI 服务网关超时（HTTP 504）"),
    }
    msg = hints.get(code, i18n.tr("AI 接口返回 HTTP {code}").format(code=code or "?"))
    return msg + (("：" + detail) if detail else "")


def _timeout(cfg: dict) -> float:
    try:
        t = float(cfg.get("ai_timeout_sec", DEFAULT_TIMEOUT_SEC))
    except (TypeError, ValueError):
        t = float(DEFAULT_TIMEOUT_SEC)
    return max(5.0, min(300.0, t))


def _post_chat(cfg: dict, messages: list, max_tokens: int, temperature: float) -> str:
    key = _api_key(cfg)
    endpoint = _endpoint(cfg)
    headers = {"Content-Type": "application/json"}
    if key:
        headers["Authorization"] = "Bearer " + key
    payload = {
        "model": _text(cfg.get("ai_model"), 120),
        "messages": messages,
        "temperature": round(float(temperature), 2),
        "max_tokens": max(16, min(4096, int(max_tokens))),
        "stream": False,
    }
    if not payload["model"]:
        raise AIError(i18n.tr("请填写模型名称"))
    try:
        resp = requests.post(endpoint, headers=headers, json=payload,
                             timeout=(min(15.0, _timeout(cfg)), _timeout(cfg)))
        resp.raise_for_status()
        data = resp.json()
    except requests.HTTPError as e:
        raise AIError(_error_from_http(e, key)) from None
    except requests.Timeout:
        raise AIError(i18n.tr("AI 请求超时，请检查接口地址或调大超时时间")) from None
    except requests.ConnectionError:
        raise AIError(i18n.tr("无法连接 AI 接口，请检查地址、端口和网络")) from None
    except requests.RequestException as e:
        raise AIError(i18n.tr("AI 请求失败：") + _safe_message(str(e), key)) from None
    except (ValueError, TypeError):
        raise AIError(i18n.tr("AI 接口返回了无法解析的数据")) from None

    try:
        choices = data.get("choices") or []
        message = choices[0].get("message") or {}
        content = message.get("content")
        if isinstance(content, list):
            content = "".join(str(x.get("text", "")) if isinstance(x, dict) else str(x)
                              for x in content)
        text = str(content or "").strip()
    except Exception:  # noqa: BLE001
        text = ""
    if not text:
        raise AIError(i18n.tr("AI 返回内容为空，请检查模型是否支持对话接口"))
    return text


def _num(value, digits: int = 1):
    try:
        return round(float(value), digits)
    except (TypeError, ValueError):
        return None


def _temp(value, cfg: dict):
    n = _num(value, 1)
    if n is None:
        return None
    if str(cfg.get("temp_unit") or "C").upper() == "F":
        return round(n * 9.0 / 5.0 + 32.0, 1)
    return n


def _compact_alarm(alarm) -> dict:
    if not isinstance(alarm, dict):
        return {}
    items = []
    for it in (alarm.get("items") or [])[:4]:
        if isinstance(it, dict):
            items.append({
                "title": _text(it.get("title"), 120),
                "type": _text(it.get("type"), 40),
                "level": _text(it.get("level"), 40),
            })
    return {
        "count": int(alarm.get("count") or 0),
        "max_level": _text(alarm.get("max_level"), 40),
        "max_type": _text(alarm.get("max_type"), 40),
        "items": items,
    }


def build_weather_brief(weather: dict, cfg: dict) -> dict:
    """把应用自己的天气数据压缩成提示词载荷（不包含任何来源密钥）。"""
    weather = weather if isinstance(weather, dict) else {}
    current = weather.get("current") or {}
    today = weather.get("today") or {}
    loc = weather.get("location") or {}
    meta = weather.get("meta") or {}
    unit = "°F" if str(cfg.get("temp_unit") or "C").upper() == "F" else "°C"

    hourly = []
    for it in (weather.get("hourly") or [])[:8]:
        if not isinstance(it, dict):
            continue
        hourly.append({
            "time": _text(it.get("time"), 20),
            "desc": _text(it.get("desc"), 40),
            "temp": _temp(it.get("temp"), cfg),
            "prob": it.get("prob"),
            "precip": it.get("precip"),
            "wind": it.get("wind"),
            "uv": it.get("uv"),
        })

    daily = []
    for it in (weather.get("daily") or [])[:4]:
        if not isinstance(it, dict):
            continue
        daily.append({
            "date": _text(it.get("date_cn") or it.get("date"), 24),
            "weekday": _text(it.get("weekday"), 20),
            "desc": _text(it.get("desc"), 40),
            "tmax": _temp(it.get("tmax"), cfg),
            "tmin": _temp(it.get("tmin"), cfg),
            "prob": it.get("prob"),
            "rain": it.get("rain"),
            "snow": it.get("snow"),
            "sunrise": _text(it.get("sunrise"), 12),
            "sunset": _text(it.get("sunset"), 12),
        })

    return {
        "location": {
            "name": _text(loc.get("name"), 80),
            "admin": _text(loc.get("admin"), 80),
            "country": _text(loc.get("country"), 80),
        },
        "updated": _text(meta.get("fetched_at") or meta.get("updated"), 40),
        "data_partial": bool(meta.get("partial")),
        "unit": unit,
        "current": {
            "temp": _temp(current.get("temp"), cfg),
            "feels": _temp(current.get("feels"), cfg),
            "desc": _text(current.get("desc"), 40),
            "is_day": current.get("is_day"),
            "humidity": current.get("humidity"),
            "pressure": current.get("pressure"),
            "visibility_km": current.get("visibility_km"),
            "wind_kmh": current.get("wind_kmh"),
            "wind_dir": _text(current.get("wind_dir"), 30),
            "wind_gust": current.get("wind_gust"),
            "precip_mm": current.get("precip_mm"),
            "uv": current.get("uv"),
            "uv_level": _text((current.get("uv_info") or {}).get("label"), 30),
            "aqi": current.get("aqi"),
            "aqi_level": _text((current.get("aqi_info") or {}).get("label"), 30),
            "pm25": current.get("pm25"),
            "pm10": current.get("pm10"),
            "alarm": _compact_alarm(current.get("alarm")),
        },
        "today": {
            "date": _text(today.get("date_cn") or today.get("date"), 24),
            "weekday": _text(today.get("weekday"), 20),
            "desc": _text(today.get("desc"), 40),
            "tmax": _temp(today.get("tmax"), cfg),
            "tmin": _temp(today.get("tmin"), cfg),
            "prob": today.get("prob"),
            "rain": today.get("rain"),
            "snow": today.get("snow"),
            "sunrise": _text(today.get("sunrise"), 12),
            "sunset": _text(today.get("sunset"), 12),
        },
        "next_hours": hourly,
        "next_days": daily,
    }


def _language_name(code: str) -> str:
    c = i18n.normalize(code)
    if c == i18n.ZH_TW:
        return "繁體中文"
    if c == i18n.EN:
        return "English"
    return "简体中文"


def build_prompt(weather: dict, cfg: dict) -> list:
    lang = _language_name(i18n.current_language())
    brief = build_weather_brief(weather, cfg)
    system = (
        "你是“天气”桌面应用内置的 AI 天气建议助手。用户消息中会给出应用已经聚合好的"
        "本地天气数据。必须遵守：\n"
        "1. 只依据用户消息中的 JSON 数据，不要联网搜索，不要补充外部信息，不要编造。\n"
        "2. 结合温度、体感、降水概率、风、紫外线、空气质量、预警以及未来几小时变化，"
        "给出具体、可执行的生活建议。\n"
        "3. 只输出 3 条建议，每条一行，以“• ”开头；每条尽量控制在 45 个汉字以内"
        "（英文/繁体按相应长度）。\n"
        "4. 不要输出标题、Markdown、代码块、JSON、数据复述或免责声明。\n"
        "5. 数据缺失时不要猜测；涉及健康时只做一般性提醒，不做医疗诊断。\n"
        "6. 必须使用 " + lang + " 回复。"
    )
    user = (
        "以下是应用当前天气数据（JSON）：\n"
        + json.dumps(brief, ensure_ascii=False, separators=(",", ":"))
        + "\n请据此生成今天的 3 条建议。"
    )
    return [
        {"role": "system", "content": system},
        {"role": "user", "content": user},
    ]


def _clean_advice(text: str) -> str:
    s = str(text or "").replace("\r\n", "\n").strip()
    s = re.sub(r"```[a-zA-Z0-9_-]*", "", s).replace("```", "")
    out = []
    for raw in s.splitlines():
        line = raw.strip()
        if not line:
            continue
        line = re.sub(r"^[-*•]\s+", "• ", line)
        line = re.sub(r"^\d+[.、)]\s*", "• ", line)
        out.append(line)
    result = "\n".join(out) if out else s
    result = result.strip()
    return result[:1200]


def generate_advice(weather: dict, cfg: dict) -> str:
    if not is_configured(cfg):
        raise AIError(i18n.tr("AI 尚未配置，请先填写接口、模型和 API Key"))
    messages = build_prompt(weather, cfg)
    try:
        temperature = float(cfg.get("ai_temperature", DEFAULT_TEMPERATURE))
    except (TypeError, ValueError):
        temperature = DEFAULT_TEMPERATURE
    try:
        max_tokens = int(cfg.get("ai_max_tokens", DEFAULT_MAX_TOKENS))
    except (TypeError, ValueError):
        max_tokens = DEFAULT_MAX_TOKENS
    text = _post_chat(cfg, messages, max_tokens, max(0.0, min(2.0, temperature)))
    cleaned = _clean_advice(text)
    if not cleaned:
        raise AIError(i18n.tr("AI 返回内容为空，请检查模型是否支持对话接口"))
    return cleaned


def test_connection(cfg: dict) -> str:
    """真实调用一次极小请求，验证地址、端口、Key、模型四项。"""
    if not is_configured(cfg):
        raise AIError(i18n.tr("AI 尚未配置，请先填写接口、模型和 API Key"))
    messages = [
        {"role": "system", "content": "You are a connection test. Reply with exactly: OK"},
        {"role": "user", "content": "ping"},
    ]
    _post_chat(cfg, messages, 8, 0.0)
    return i18n.tr("连接成功 · {model}").format(model=_text(cfg.get("ai_model"), 120))
