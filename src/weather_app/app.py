# -*- coding: utf-8 -*-
"""应用入口：QApplication + QML 引擎 + 后端桥接"""
import json
import os
import sys
import threading
import time

from PySide6.QtCore import QObject, QTimer, Signal, Slot, QUrl
from PySide6.QtGui import QDesktopServices, QImage

from . import ai, config, feedback, fetch, i18n, places
from .cache import Cache

AUTO_REFRESH_MS = 10 * 60 * 1000  # 每 10 分钟自动刷新

# 数据获取失败后的自动重试时刻（秒，相对"首次失败"那一刻计算，不是累加间隔）
# 三次都失败就放弃，等下一次自动刷新（refresh_minutes）
RETRY_DELAYS_S = (5.0, 15.0, 20.0)


class Backend(QObject):
    """QML 侧可调用的后端桥：请求数据 / 自动刷新 / 打开链接"""
    loadingChanged = Signal(bool)
    dataLoaded = Signal(dict)
    errorOccurred = Signal(str)
    languageChanged = Signal(str)
    # AI 天气建议（后台线程 → 主线程信号）
    aiBusyChanged = Signal(bool)
    aiAdviceReady = Signal(str)
    aiAdviceError = Signal(str)
    aiTestFinished = Signal(bool, str)
    # 用户反馈（走 Web3Forms，公开 access key，无邮箱密码）
    feedbackBusyChanged = Signal(bool)
    feedbackFinished = Signal(bool, str)
    # 桌面小组件开关变化（设置页 → 主程序创建/销毁小组件窗口）
    widgetEnabledChanged = Signal(bool)
    # 托盘右键：由 main.py 发过来（逻辑像素坐标），QML 收到后弹出菜单
    trayMenuRequested = Signal(int, int)
    # 内部信号：QTimer 只能在主线程起停，取数线程里的失败要先交回主线程
    _retryNeeded = Signal(int, str)     # (seq, 错误文案) —— 请求安排下一次重试
    _attemptDone = Signal(int)          # (seq) —— 一次取数尝试结束
    _aiResult = Signal(int, bool, str)  # (seq, ok, 文案) —— AI 请求结束
    _aiTestResult = Signal(int, bool, str)
    _feedbackResult = Signal(int, bool, str)

    def __init__(self, cfg: dict):
        super().__init__()
        self._cfg = cfg
        self._busy = False
        self._last_query = ""
        self._seq = 0  # 请求序号：新请求覆盖旧请求，旧线程返回后不得再改状态
        refresh_min = cfg.get("refresh_minutes", 10)
        self._timer = QTimer(self)
        self._timer.setInterval(refresh_min * 60 * 1000)
        self._timer.timeout.connect(self._auto_refresh)
        self._timer.start()

        # 兜底看门狗：即使 fetch 内部出现未预期阻塞，也必须在有限时间内结束加载态
        self._watchdog = QTimer(self)
        self._watchdog.setSingleShot(True)
        self._watchdog.timeout.connect(self._on_watchdog)

        # 失败自动重试：5s / 15s / 20s（相对首次失败时刻），用完就等自动刷新
        self._retry_timer = QTimer(self)
        self._retry_timer.setSingleShot(True)
        self._retry_timer.timeout.connect(self._on_retry_timer)
        self._retry_query = None
        self._retry_idx = 0          # 下一次要用 RETRY_DELAYS_S 的第几档；>=3 表示用完
        self._retry_start = 0.0      # 首次失败的时刻（time.monotonic）
        self._retryNeeded.connect(self._on_retry_needed)
        self._attemptDone.connect(self._on_attempt_done)

        # AI 状态：只保留最近一次天气载荷；API Key 永远不进入 QML/日志。
        self._last_weather = None
        self._ai_seq = 0
        self._ai_busy = False
        self._ai_test_seq = 0
        self._ai_test_busy = False
        self._aiResult.connect(self._on_ai_result)
        self._aiTestResult.connect(self._on_ai_test_result)

        # 反馈状态：一次只允许一条在飞，避免连点重复投递
        self._feedback_seq = 0
        self._feedback_busy = False
        self._feedbackResult.connect(self._on_feedback_result)

    def _on_watchdog(self):
        if not self._busy:
            return
        self._seq += 1  # 让仍在运行的旧线程失效
        self._busy = False
        self.loadingChanged.emit(False)
        self.errorOccurred.emit(i18n.tr("请求超时（等待过久），已停止加载。请检查网络后重试。"))

    # ---------- 配置读写 ----------
    def _config_path(self) -> str:
        path = os.path.join(config.base_dir(), "config.json")
        if not os.path.exists(path):
            config.ensure_template_config()
        return path

    def _write_config(self, values: dict) -> bool:
        """原子写回 config.json，避免写到一半断电/被杀进程导致文件损坏。"""
        try:
            path = self._config_path()
            data = {}
            if os.path.exists(path):
                for enc in ("utf-8-sig", "utf-8", "gbk"):
                    try:
                        with open(path, "r", encoding=enc) as f:
                            data = json.load(f) or {}
                        break
                    except UnicodeDecodeError:
                        continue
            if not isinstance(data, dict):
                data = {}
            data.update(values)
            tmp = path + ".tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(data, f, ensure_ascii=False, indent=2)
            os.replace(tmp, path)
            return True
        except Exception as e:  # noqa: BLE001
            self.report("write config err: " + str(e))
            return False

    def _auto_refresh(self):
        if self._last_query is not None and not self._busy:
            self.request(self._last_query)

    @Slot(str)
    def request(self, query: str = ""):
        # 同一个地名再来一次（刷新按钮 / 自动刷新）：沿用上次地区选择器解析出的坐标
        loc = None
        if (query or "") == (self._last_query or "") and getattr(self, "_last_loc", None):
            loc = self._last_loc
        self._start(query, loc)

    @Slot(str, str, str)
    def requestRegion(self, prov: str, city: str, area: str):
        """地区选择器选完省/市/区县：用行政区划坐标直接定位，不再走地名模糊匹配。"""
        try:
            loc = places.resolve_region(prov, city, area)
        except Exception as e:  # noqa: BLE001
            self.report("region resolve err: " + str(e))
            loc = None
        if not loc:
            self.errorOccurred.emit(i18n.tr("这个地区暂时无法定位，试试直接搜索城市名"))
            return
        label = "".join(x for x in (prov, city or "", area or "") if x)
        self._start(label, loc)

    def _start(self, query: str, loc: dict):
        # 允许用户手动搜索覆盖正在进行的请求：旧线程会被序号作废，不再卡住 loading
        self._cfg = config.load_config()  # 每次重读，确保拿到最新的 last_city
        self._last_query = query or ""
        self._last_loc = loc
        self._timer.start()  # 手动点击刷新后，下次自动刷新从此刻重新计
        self._seq += 1
        seq = self._seq
        self._busy = True
        self._retry_timer.stop()          # 新一轮请求：清掉上一轮还没执行的重试
        self._retry_idx = 0
        self._retry_start = 0.0
        self._retry_query = query or None
        self._retry_loc = loc
        self.loadingChanged.emit(True)
        try:
            timeout_sec = float(self._cfg.get("timeout_sec", 20) or 20)
        except (TypeError, ValueError):
            timeout_sec = 20.0
        timeout_sec = max(5.0, min(60.0, timeout_sec))
        self._watchdog.start(int((timeout_sec + 35) * 1000))
        # 缓存先行：有缓存立即上屏（秒开），过期缓存也先用，后台线程再强制拉新数据覆盖。
        # 但超过 6 小时的旧缓存不再直接上屏，避免换城市/断网时长期显示旧数据与旧预警。
        key = fetch.cache_key(query or "", self._cfg)
        hit = Cache(self._cfg).get(key, allow_stale=True)
        if hit:
            age = time.time() - float(hit.get("_ts") or 0)
            if age > 6 * 3600:
                hit = None
        if hit:
            # 缓存译文放到后台线程：主线程不再为几百条文案做递归翻译，
            # 避免"启动瞬间窗口卡一下"（缓存命中也几乎无感，只是晚几毫秒上屏）。
            def _prewarm():
                try:
                    payload = i18n.localize(hit)
                    if seq == self._seq:
                        self._last_weather = payload
                        self.dataLoaded.emit(payload)
                except Exception:  # noqa: BLE001
                    pass

            threading.Thread(target=_prewarm, daemon=True).start()

        threading.Thread(target=self._work, args=(seq, query or None, False, loc), daemon=True).start()

    # ---------- 取数 + 失败重试 ----------
    def _work(self, seq: int, query, is_retry: bool, loc=None):
        """取数线程：成功就上屏，失败交回主线程按 5s/15s/20s 重试。"""
        try:
            payload = fetch.fetch_weather(query, self._cfg, use_cache=False, loc=loc)
            if seq != self._seq:
                return
            self._retry_idx = 0
            self._retry_start = 0.0
            payload = i18n.localize(payload)
            self._last_weather = payload
            self.dataLoaded.emit(payload)
            self._attemptDone.emit(seq)
            if not is_retry:
                self._busy = False
                self.loadingChanged.emit(False)
        except Exception as e:  # noqa: BLE001
            if seq != self._seq:
                return
            self._retryNeeded.emit(seq, str(e))

    def _on_attempt_done(self, seq: int):
        """主线程收尾：停看门狗（QTimer 不能在工作线程里 stop）。"""
        self._watchdog.stop()

    def _on_retry_needed(self, seq: int, msg: str):
        """数据获取失败 → 按 5s / 15s / 20s 再试；三次用完才报错并等自动刷新。"""
        if seq != self._seq:
            return
        self._watchdog.stop()  # 等待重试期间不占用看门狗，重试真正开始时再起
        if self._retry_start <= 0.0:
            self._retry_start = time.monotonic()
        if self._retry_idx >= len(RETRY_DELAYS_S):
            # 三次重试都失败：结束加载态、报一次错，然后只等 refresh_minutes 后的自动刷新
            self._retry_idx = 0
            self._retry_start = 0.0
            self._busy = False
            self.loadingChanged.emit(False)
            self.errorOccurred.emit(
                i18n.tr(msg) + " · " + i18n.tr("已自动重试 3 次仍失败，将在下次自动刷新时重试")
            )
            return
        target = self._retry_start + RETRY_DELAYS_S[self._retry_idx]
        self._retry_idx += 1
        remain = target - time.monotonic()
        self._retry_timer.start(max(150, int(remain * 1000)))

    def _on_retry_timer(self):
        """到点：起一次后台重试（不打扰界面，成功就用 dataLoaded 直接上屏）。"""
        if self._retry_idx <= 0:
            return
        try:
            timeout_sec = float(self._cfg.get("timeout_sec", 20) or 20)
        except (TypeError, ValueError):
            timeout_sec = 20.0
        timeout_sec = max(5.0, min(60.0, timeout_sec))
        self._watchdog.start(int((timeout_sec + 35) * 1000))
        threading.Thread(target=self._work, args=(self._seq, self._retry_query, True, self._retry_loc), daemon=True).start()

    @Slot(str, result=str)
    def suggest(self, text: str):
        """搜索候选：本地区县/常用城市/国外别名前缀匹配（同步返回 JSON）"""
        try:
            from weather_app import geo
            items = geo.suggest_candidates(text)
            # 地名跟着界面语言走（英文/繁体），界面文案仍由 QML 的 tr() 处理
            for it in items:
                try:
                    it["label"] = places.localize_name(it.get("label", ""))
                    it["sub"] = places.localize_name(it.get("sub", ""))
                except Exception:  # noqa: BLE001
                    pass
            return json.dumps(items, ensure_ascii=False)
        except Exception as e:  # noqa: BLE001
            self.report("suggest err: " + str(e))
            return "[]"

    # ---------- 地名多语言 / 地区选择 ----------
    @Slot(str, result=str)
    def placeText(self, name: str) -> str:
        """地名（城市/省/国家）按当前语言显示：中文原样、繁体转、英文用拼音/标准名。"""
        try:
            return places.localize_name(name)
        except Exception:  # noqa: BLE001
            return name

    @Slot(result=str)
    def regions(self) -> str:
        """中国 省/市/区县 三级数据（JSON 字符串，地区选择器首次打开时取一次）"""
        try:
            return places.regions_json()
        except Exception as e:  # noqa: BLE001
            self.report("regions err: " + str(e))
            return "{}"

    @Slot(QObject, int, result=bool)
    def beginSystemResize(self, window, edges: int) -> bool:
        """无边框窗口从边缘/四角缩放：交给系统原生缩放循环（平滑、可贴边）。

        测试环境可设 WEATHER_NO_SYSTEM_RESIZE=1 强制返回 False，走 QML 手动兜底。
        """
        if os.environ.get("WEATHER_NO_SYSTEM_RESIZE") == "1":
            return False
        try:
            from PySide6.QtCore import Qt
            if window is None:
                return False
            return bool(window.startSystemResize(Qt.Edges(int(edges))))
        except Exception:  # noqa: BLE001
            return False

    @Slot(str)
    def openLink(self, url: str):
        QDesktopServices.openUrl(QUrl(url))

    # ---------- 多语言 ----------
    @Slot(str, result=str)
    def translate(self, text: str) -> str:
        """QML 侧的 tr(...)：把简体原文译成当前语言。"""
        return i18n.tr(text)

    @Slot(result=str)
    def currentLanguage(self) -> str:
        return i18n.current_language()

    @Slot(str)
    def applyLanguage(self, lang: str):
        """切换界面语言：写盘 → 切词典 → 通知外层重建界面。"""
        code = i18n.normalize(lang)
        if not self._write_config({"language": code}):
            return
        i18n.set_language(code)
        self._cfg = config.load_config()
        self.languageChanged.emit(code)

    @Slot(str)
    def saveTheme(self, theme: str):
        """持久化深浅色主题（dark/light）到 config.json"""
        self._write_config({"theme": theme if theme in ("dark", "light") else "dark"})

    @Slot(int)
    def setRefreshInterval(self, minutes: int):
        """设置天气数据自动刷新间隔（分钟），并立即重启定时器"""
        v = max(1, int(minutes))
        if self._write_config({"refresh_minutes": v}):
            self._timer.setInterval(v * 60 * 1000)
            self._timer.start()

    @Slot(int)
    def setAlarmInterval(self, minutes: int):
        """设置预警更新间隔（分钟）"""
        self._write_config({"alarm_minutes": max(5, int(minutes))})

    @Slot(int)
    def setTimeoutSec(self, seconds: int):
        """设置网络连接超时（秒）"""
        self._write_config({"timeout_sec": max(5, int(seconds))})

    @Slot(str)
    def setTempUnit(self, unit: str):
        """设置温度单位（C/F）"""
        self._write_config({"temp_unit": unit if unit in ("C", "F") else "C"})

    @Slot(str)
    def setAnimLevel(self, level: str):
        """设置动画效果强度（full/simple/off）"""
        self._write_config({"anim_level": level if level in ("full", "simple", "off") else "full"})

    @Slot(str)
    def setBackupSource(self, source: str):
        """设置连接失败后的备用数据源（auto/wttr/chinacom）"""
        self._write_config({"backup_source": source if source in ("auto", "wttr", "chinacom") else "auto"})

    @Slot(float)
    def setHoverBrightness(self, brightness: float):
        """设置鼠标跟随亮度（0.0 ~ 2.0）"""
        self._write_config({"hover_brightness": max(0.0, min(2.0, float(brightness)))})

    @Slot(str, result=bool)
    def saveSettings(self, payload: str) -> bool:
        """一次性保存设置面板的全部草稿值（点击“保存配置”后才调用）。"""
        try:
            s = json.loads(payload)
            if not isinstance(s, dict):
                return False

            def _int(key, default, lo, hi):
                try:
                    v = int(s.get(key, default))
                except (TypeError, ValueError):
                    v = default
                return max(lo, min(hi, v))

            def _float(key, default, lo, hi):
                try:
                    v = float(s.get(key, default))
                except (TypeError, ValueError):
                    v = default
                return max(lo, min(hi, v))

            ai_base, ai_port = ai.split_url_port(
                s.get("ai_base_url", ai.DEFAULT_BASE_URL),
                _int("ai_port", 443, 1, 65535))
            values = {
                "refresh_minutes": _int("refresh_minutes", 10, 1, 720),
                "alarm_minutes": _int("alarm_minutes", 30, 5, 720),
                "timeout_sec": _int("timeout_sec", 20, 5, 60),
                "temp_unit": s.get("temp_unit") if s.get("temp_unit") in ("C", "F") else "C",
                "anim_level": s.get("anim_level") if s.get("anim_level") in ("full", "simple", "off") else "full",
                "bg_motion": bool(s.get("bg_motion", True)),
                "backup_source": s.get("backup_source") if s.get("backup_source") in ("auto", "wttr", "chinacom") else "auto",
                "hover_brightness": round(_float("hover_brightness", 1.0, 0.0, 2.0), 3),
                "glass_refraction": round(_float("glass_refraction", 20.0, 0.0, 60.0), 1),
                "glass_float": bool(s.get("glass_float", True)),
                "mouse_follow": bool(s.get("mouse_follow", True)),
                "theme": s.get("theme") if s.get("theme") in ("dark", "light") else "dark",
                "language": i18n.normalize(s.get("language")),
                "ai_enabled": bool(s.get("ai_enabled", True)),
                "ai_base_url": ai_base,
                "ai_port": ai_port,
                "ai_model": str(s.get("ai_model") or ai.DEFAULT_MODEL).strip()[:120],
                "ai_timeout_sec": _int("ai_timeout_sec", 60, 5, 300),
                "ai_temperature": round(_float("ai_temperature", 0.4, 0.0, 2.0), 2),
                "ai_max_tokens": _int("ai_max_tokens", 600, 64, 4096),
            }
            # 密钥字段留空 = 保持已保存的 Key；只有明确输入或点“清除”才覆盖。
            typed_key = s.get("ai_api_key")
            if isinstance(typed_key, str) and typed_key.strip():
                values["ai_api_key"] = typed_key.strip()
            elif bool(s.get("ai_clear_key")):
                values["ai_api_key"] = ""
            if not self._write_config(values):
                return False
            self._cfg = config.load_config()
            self._timer.setInterval(values["refresh_minutes"] * 60 * 1000)
            self._timer.start()
            return True
        except Exception as e:  # noqa: BLE001
            self.report("saveSettings err: " + str(e))
            return False

    @Slot(str, result=bool)
    def saveGlassLayout(self, layout_json: str) -> bool:
        """保存玻璃卡片拖动偏移 {layoutKey: [dx, dy]}。"""
        try:
            raw = json.loads(layout_json or "{}")
            clean = {}
            if isinstance(raw, dict):
                for k, v in list(raw.items())[:24]:
                    if not isinstance(k, str) or not k:
                        continue
                    if not isinstance(v, (list, tuple)) or len(v) != 2:
                        continue
                    try:
                        dx = round(max(-2000.0, min(2000.0, float(v[0]))), 1)
                        dy = round(max(-2000.0, min(2000.0, float(v[1]))), 1)
                    except (TypeError, ValueError):
                        continue
                    clean[k[:32]] = [dx, dy]
            return self._write_config({"glass_layout": clean})
        except Exception as e:  # noqa: BLE001
            self.report("saveGlassLayout err: " + str(e))
            return False

    # ---------- AI 天气建议 ----------
    @Slot(result=bool)
    def aiConfigured(self) -> bool:
        """QML 判断是否已具备生成条件；不返回任何密钥信息。"""
        try:
            return ai.is_configured(config.load_config())
        except Exception:  # noqa: BLE001
            return False

    @Slot(result=bool)
    def requestAiAdvice(self) -> bool:
        """用后端最近一次天气载荷请求 AI 建议（不联网搜索天气）。"""
        if self._ai_busy:
            return False
        cfg = config.load_config()
        self._cfg = cfg
        if not ai.is_configured(cfg):
            self.aiAdviceError.emit(i18n.tr("AI 尚未配置，请先在“设置 AI”中填写接口、模型和 API Key"))
            return False
        if not self._last_weather:
            self.aiAdviceError.emit(i18n.tr("尚无天气数据，暂时无法生成 AI 建议"))
            return False
        self._ai_seq += 1
        seq = self._ai_seq
        self._ai_busy = True
        self.aiBusyChanged.emit(True)
        threading.Thread(target=self._ai_work, args=(seq, cfg, self._last_weather),
                         daemon=True).start()
        return True

    def _ai_work(self, seq: int, cfg: dict, weather: dict):
        try:
            text = ai.generate_advice(weather, cfg)
            self._aiResult.emit(seq, True, text)
        except ai.AIError as e:
            self._aiResult.emit(seq, False, self._safe_ai_error(e, cfg))
        except Exception as e:  # noqa: BLE001
            self._aiResult.emit(seq, False, i18n.tr("AI 请求失败：") + self._safe_ai_error(e, cfg))

    def _safe_ai_error(self, exc: Exception, cfg: dict) -> str:
        msg = str(exc or "").strip() or i18n.tr("未知错误")
        key = str(cfg.get("ai_api_key") or "").strip()
        if key:
            msg = msg.replace(key, "***")
        return msg[:360]

    def _on_ai_result(self, seq: int, ok: bool, text: str):
        if seq != self._ai_seq:
            return
        self._ai_busy = False
        self.aiBusyChanged.emit(False)
        if ok:
            self.aiAdviceReady.emit(text)
        else:
            self.aiAdviceError.emit(text)

    @Slot(str, result=bool)
    def testAiConnection(self, payload: str) -> bool:
        """用设置页草稿测试连接；只返回成功/错误文案，不回显 Key。"""
        if self._ai_test_busy:
            return False
        try:
            s = json.loads(payload or "{}")
            if not isinstance(s, dict):
                return False
            cfg = config.load_config()
            base, port = ai.split_url_port(
                s.get("ai_base_url", cfg.get("ai_base_url", ai.DEFAULT_BASE_URL)),
                s.get("ai_port", cfg.get("ai_port", 443)))
            try:
                port = max(1, min(65535, int(port)))
            except (TypeError, ValueError):
                port = 443
            cfg.update({
                "ai_enabled": True,  # 测试不受“启用 AI 建议”开关影响
                "ai_base_url": base,
                "ai_port": port,
                "ai_model": str(s.get("ai_model") or cfg.get("ai_model") or "").strip()[:120],
                "ai_timeout_sec": max(5, min(300, int(s.get("ai_timeout_sec", 60) or 60))),
                "ai_temperature": 0.0,
            })
            typed = s.get("ai_api_key")
            if isinstance(typed, str) and typed.strip():
                cfg["ai_api_key"] = typed.strip()
            elif bool(s.get("ai_clear_key")):
                cfg["ai_api_key"] = ""
            if not ai.is_configured(cfg):
                self.aiTestFinished.emit(False, i18n.tr("AI 尚未配置，请先填写接口、模型和 API Key"))
                return False
        except Exception as e:  # noqa: BLE001
            self.aiTestFinished.emit(False, i18n.tr("AI 配置格式不正确：") + self._safe_ai_error(e, {}))
            return False
        self._ai_test_seq += 1
        seq = self._ai_test_seq
        self._ai_test_busy = True
        threading.Thread(target=self._ai_test_work, args=(seq, cfg), daemon=True).start()
        return True

    def _ai_test_work(self, seq: int, cfg: dict):
        try:
            msg = ai.test_connection(cfg)
            self._aiTestResult.emit(seq, True, msg)
        except ai.AIError as e:
            self._aiTestResult.emit(seq, False, self._safe_ai_error(e, cfg))
        except Exception as e:  # noqa: BLE001
            self._aiTestResult.emit(seq, False, i18n.tr("连接失败：") + self._safe_ai_error(e, cfg))

    def _on_ai_test_result(self, seq: int, ok: bool, msg: str):
        if seq != self._ai_test_seq:
            return
        self._ai_test_busy = False
        self.aiTestFinished.emit(ok, msg)

    # ---------- 用户反馈 ----------
    @Slot(result=bool)
    def feedbackReady(self) -> bool:
        """通道是否已启用（有没有 access key）。不返回 key 本身。"""
        try:
            return feedback.is_ready(config.load_config())
        except Exception:  # noqa: BLE001
            return False

    @Slot(str, result=bool)
    def saveFeedbackKey(self, key: str) -> bool:
        """只改写 feedback_key 这一个键，不触碰任何其它设置（尤其是 API Key）。"""
        try:
            return config.save_setting("feedback_key", str(key or "").strip()[:160])
        except Exception:  # noqa: BLE001
            return False

    @Slot(str, str, str, result=bool)
    def sendFeedback(self, category: str, content: str, contact: str) -> bool:
        if self._feedback_busy:
            return False
        try:
            cfg = config.load_config()
        except Exception:  # noqa: BLE001
            cfg = {}
        if not feedback.is_ready(cfg):
            self.feedbackFinished.emit(
                False, i18n.tr("反馈邮件通道还没启用，需要先填入 access key"))
            return False

        city = ""
        try:
            loc = (self._last_weather or {}).get("location") or {}
            city = str(loc.get("name") or "")
        except Exception:  # noqa: BLE001
            city = ""

        self._feedback_seq += 1
        seq = self._feedback_seq
        self._feedback_busy = True
        self.feedbackBusyChanged.emit(True)
        threading.Thread(
            target=self._feedback_work,
            args=(seq, cfg, category, content, contact, city),
            daemon=True,
        ).start()
        return True

    def _feedback_work(self, seq: int, cfg: dict, category: str,
                       content: str, contact: str, city: str):
        try:
            msg = feedback.submit(cfg, category, content, contact,
                                  version=config.APP_VERSION, city=city)
            self._feedbackResult.emit(seq, True, msg)
        except feedback.FeedbackError as e:
            self._feedbackResult.emit(seq, False, str(e))
        except Exception as e:  # noqa: BLE001
            self._feedbackResult.emit(seq, False, i18n.tr("发送失败：") + str(e)[:180])

    def _on_feedback_result(self, seq: int, ok: bool, msg: str):
        if seq != self._feedback_seq:
            return
        self._feedback_busy = False
        self.feedbackBusyChanged.emit(False)
        self.feedbackFinished.emit(ok, msg)

    # ---------- 关闭行为 / 桌面小组件 ----------
    @Slot(result=str)
    def closeAction(self) -> str:
        """关闭按钮当前行为：ask / tray / quit"""
        try:
            return str(config.load_config().get("close_action") or "ask")
        except Exception:  # noqa: BLE001
            return "ask"

    @Slot(str, result=bool)
    def setCloseAction(self, action: str) -> bool:
        a = str(action or "").strip()
        if a not in ("ask", "tray", "quit"):
            return False
        ok = config.save_setting("close_action", a)
        if ok:
            self._cfg["close_action"] = a
        return ok

    @Slot(result=bool)
    def widgetEnabled(self) -> bool:
        try:
            return bool(config.load_config().get("widget_enabled", False))
        except Exception:  # noqa: BLE001
            return False

    @Slot(bool, result=bool)
    def setWidgetEnabled(self, on: bool) -> bool:
        ok = config.save_setting("widget_enabled", bool(on))
        if ok:
            self._cfg["widget_enabled"] = bool(on)
            self.widgetEnabledChanged.emit(bool(on))
        return ok

    @Slot(int, int)
    def widgetMoved(self, x: int, y: int) -> None:
        """记住小组件位置（拖动结束后调用）"""
        try:
            config.save_setting("widget_pos", [int(x), int(y)])
        except Exception:  # noqa: BLE001
            pass

    @Slot(QObject)
    def widgetAttach(self, item) -> None:
        """把小组件那个独立窗口对象交给后端。

        小组件是 createObject(null) 单独建的顶层窗，和主窗是两个 QWindow，
        之前 _win 指的是主窗（结果所有窗口操作都打到最大化主窗上）。
        QML 把自己的 contentItem 传进来，从这里反查 QQuickWindow 最稳。
        """
        try:
            import shiboken6
            from PySide6.QtQuick import QQuickWindow

            ptr = shiboken6.getCppPointer(item)[0]
            w = shiboken6.wrapInstance(ptr, QQuickWindow)
            self._widget_win = w
        except Exception:  # noqa: BLE001
            pass

    @Slot(result=bool)
    def mouseButtonDown(self) -> bool:
        """托盘菜单用：查一下此刻鼠标左/右键是不是按下状态。

        Qt.Popup 在外面的窗口上点击时不一定会收到事件（本进程没激活），
        菜单会一直挂着，所以 QML 起个定时器问这里，点外面就自己收起。
        """
        import sys as _sys
        if _sys.platform != "win32":
            return False
        import ctypes
        u = ctypes.windll.user32
        return bool(u.GetAsyncKeyState(0x01) & 0x8000) or bool(u.GetAsyncKeyState(0x02) & 0x8000)

    @Slot(int, int, int, int)
    def widgetGeom(self, x: int, y: int, w: int, h: int) -> None:
        """小组件窗口位置和尺寸一次下发。

        以前在 QML 里分别写 x/width，Qt 会分成两次 SetWindowPos（先改尺寸、再挪位置），
        中间那一帧就是"新宽度 + 旧位置"，肉眼看到的就是卡片横跳/闪一下。
        这里一次 setGeometry，Windows 只收到一个 SetWindowPos(MOVE|SIZE)，没有中间态。
        """
        win = getattr(self, "_widget_win", None)
        if win is None:
            return
        try:
            win.setGeometry(int(x), int(y), max(1, int(w)), max(1, int(h)))
        except Exception:  # noqa: BLE001
            pass

    @Slot(bool)
    def setWindowMaximized(self, on: bool) -> None:
        """记住主窗口是否最大化：下次启动直接按这个状态打开，
        不再固定掉回 1260×860 的窗口态。只在值真的变化时写盘，避免拖动窗口时反复 IO。"""
        try:
            if bool(self._cfg.get("win_maximized", True)) == bool(on):
                return
        except Exception:  # noqa: BLE001
            pass
        try:
            if config.save_setting("win_maximized", bool(on)):
                self._cfg["win_maximized"] = bool(on)
        except Exception:  # noqa: BLE001
            pass

    @Slot(str, result=bool)
    def setWidgetPos(self, pos_json: str) -> bool:
        """清空/写回小组件位置；传 "[]" 表示回到默认右上角"""
        try:
            data = json.loads(pos_json)
            if not isinstance(data, list):
                return False
            return config.save_setting("widget_pos", data)
        except Exception:  # noqa: BLE001
            return False

    @Slot()
    def quitApp(self) -> None:
        """设置页里的「退出应用」（托盘模式下唯一的正常退出入口）"""
        from PySide6.QtCore import QCoreApplication
        QCoreApplication.quit()

    @Slot(result="QVariantList")
    def cursorPos(self):
        """全局鼠标位置（逻辑像素，与 QML 窗口坐标同一套）。

        桌面小组件是置顶的 Tool 窗口，Windows 下拿不到可靠的 hover 事件，
        所以由 QML 侧定时轮询这个值判断鼠标是否落在卡片上。
        """
        try:
            from PySide6.QtGui import QCursor
            p = QCursor.pos()
            return [p.x(), p.y()]
        except Exception:  # noqa: BLE001
            return [0, 0]

    @Slot(result=bool)
    def leftButtonDown(self) -> bool:
        """左键是否按下（仅 Windows 有效），用于小组件的点击判定。"""
        try:
            import ctypes
            return bool(ctypes.windll.user32.GetAsyncKeyState(0x01) & 0x8000)
        except Exception:  # noqa: BLE001
            return False

    @Slot(result=str)
    def getSettings(self):
        """返回当前设置 JSON（绝不包含 ai_api_key 明文）。"""
        try:
            data = config.load_config()
            ai_base, ai_port = ai.split_url_port(
                data.get("ai_base_url", ai.DEFAULT_BASE_URL),
                data.get("ai_port", 443))
            key_set = bool(str(data.get("ai_api_key") or "").strip())
            ai_cfg = dict(data)
            ai_cfg["ai_base_url"] = ai_base
            ai_cfg["ai_port"] = ai_port
            return json.dumps({
                "refresh_minutes": data.get("refresh_minutes", 10),
                "alarm_minutes": data.get("alarm_minutes", 30),
                "timeout_sec": data.get("timeout_sec", 20),
                "temp_unit": data.get("temp_unit", "C"),
                "anim_level": data.get("anim_level", "full"),
                "bg_motion": bool(data.get("bg_motion", True)),
                "backup_source": data.get("backup_source", "auto"),
                "hover_brightness": data.get("hover_brightness", 1.0),
                "glass_refraction": data.get("glass_refraction", 20.0),
                "glass_float": data.get("glass_float", True),
                "mouse_follow": data.get("mouse_follow", True),
                "glass_layout": data.get("glass_layout", {}),
                "theme": data.get("theme", "dark"),
                "language": i18n.normalize(data.get("language")),
                "ai_enabled": bool(data.get("ai_enabled", True)),
                "ai_base_url": ai_base or ai.DEFAULT_BASE_URL,
                "ai_port": ai_port,
                "ai_model": data.get("ai_model", ai.DEFAULT_MODEL),
                "ai_timeout_sec": data.get("ai_timeout_sec", 60),
                "ai_temperature": data.get("ai_temperature", 0.4),
                "ai_max_tokens": data.get("ai_max_tokens", 600),
                "ai_has_key": key_set,
                "ai_configured": ai.is_configured(ai_cfg),
                "close_action": data.get("close_action", "ask"),
                "widget_enabled": bool(data.get("widget_enabled", False)),
                "widget_pos": data.get("widget_pos", []),
            }, ensure_ascii=False)
        except Exception:
            return json.dumps({
                "refresh_minutes": 10, "alarm_minutes": 30,
                "timeout_sec": 20, "temp_unit": "C", "anim_level": "full",
                "backup_source": "auto", "hover_brightness": 1.0,
                "glass_refraction": 20.0,
                "glass_float": True, "mouse_follow": True,
                "glass_layout": {}, "theme": "dark", "language": "zh-CN",
                "ai_enabled": True, "ai_base_url": ai.DEFAULT_BASE_URL,
                "ai_port": 443, "ai_model": ai.DEFAULT_MODEL,
                "ai_timeout_sec": 60, "ai_temperature": 0.4,
                "ai_max_tokens": 600, "ai_has_key": False, "ai_configured": False,
                "close_action": "ask", "widget_enabled": False, "widget_pos": [],
            })

    @Slot(str)
    def report(self, s: str):
        """QML 侧调试回传（开发用）"""
        print("QML-REPORT:", s)

    @Slot(QImage, str)
    def saveImage(self, img: QImage, path: str):
        img.save(path)
        print("saved:", path)
