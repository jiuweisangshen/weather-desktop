"""反馈投递：走 Web3Forms 的表单接口。

为什么不直接 SMTP：把邮箱密码/授权码写进程序，一旦这份源码进了公开仓库就等于
把邮箱交出去。Web3Forms 的 access_key 本来就是设计成可以放在客户端的公开串，
泄漏最坏结果是有人往收件箱塞垃圾邮件，随时可以在后台撤销重发。密钥只落在
本机 config.json 的 feedback_key 里，不进仓库、不进安装包。
"""

from __future__ import annotations

import os
import platform
import time

import requests

WEB3FORMS_URL = "https://api.web3forms.com/submit"
# 反馈收件地址（用户指定）
TARGET_EMAIL = "jiuweisangshenzxy2025@outlook.com"
APP_NAME = "天气"

# 兜底：没有配置也没给环境变量时留空，界面会提示去填
DEFAULT_ACCESS_KEY = ""


class FeedbackError(Exception):
    """反馈投递失败，message 直接面向用户显示。"""


def access_key(cfg: dict | None) -> str:
    key = str((cfg or {}).get("feedback_key") or "").strip()
    if not key:
        key = str(os.environ.get("WEATHER_FEEDBACK_KEY") or "").strip()
    if not key:
        key = DEFAULT_ACCESS_KEY
    return key


def is_ready(cfg: dict | None) -> bool:
    return bool(access_key(cfg))


def _message_body(category: str, content: str, contact: str,
                  version: str, city: str) -> str:
    lines = [
        content.strip(),
        "",
        "----",
        "反馈类型：" + (category or "其他"),
        "联系方式：" + (contact.strip() or "（未填写）"),
        "所在城市：" + (city or "（未知）"),
        "版本：" + (version or "（未知）"),
        "系统：" + platform.platform(),
        "时间：" + time.strftime("%Y-%m-%d %H:%M:%S"),
    ]
    return "\n".join(lines)


def submit(cfg: dict | None, category: str, content: str,
           contact: str = "", version: str = "", city: str = "") -> str:
    """发送一条反馈，成功返回提示文案，失败抛 FeedbackError。"""
    key = access_key(cfg)
    if not key:
        raise FeedbackError("反馈通道还没启用：需要先填入 Web3Forms 的 access key")

    text = (content or "").strip()
    if len(text) < 4:
        raise FeedbackError("反馈内容太短了，写两句再发")

    subject = "[%s 反馈] %s · %s" % (
        APP_NAME, (category or "其他"), time.strftime("%Y-%m-%d %H:%M"))

    payload = {
        "access_key": key,
        "subject": subject,
        "from_name": APP_NAME + " 桌面版",
        "replyto": (contact.strip() or TARGET_EMAIL),
        "message": _message_body(category, text, contact, version, city),
        # 下面这些会被 Web3Forms 原样转发，方便在邮件里直接看
        "反馈类型": category or "其他",
        "联系方式": contact.strip() or "（未填写）",
        "版本": version or "",
        "所在城市": city or "",
        "to_email": TARGET_EMAIL,
    }

    try:
        resp = requests.post(WEB3FORMS_URL, json=payload, timeout=20,
                             headers={"Accept": "application/json"})
    except requests.Timeout:
        raise FeedbackError("发送超时，检查一下网络再试") from None
    except requests.RequestException as e:
        raise FeedbackError("网络错误：" + str(e)[:160]) from None

    if resp.status_code >= 400:
        raise FeedbackError("服务返回 HTTP %d，稍后再试" % resp.status_code)

    try:
        data = resp.json()
    except ValueError:
        raise FeedbackError("服务返回了无法解析的内容") from None

    if not isinstance(data, dict) or not data.get("success"):
        msg = ""
        if isinstance(data, dict):
            msg = str(data.get("message") or "").strip()
        raise FeedbackError(msg[:200] or "服务拒绝了这次提交")

    return "已发送到 " + TARGET_EMAIL