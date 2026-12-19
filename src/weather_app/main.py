# -*- coding: utf-8 -*-
"""天气 · 主程序入口
用法（开发）:  .venv\\Scripts\\python.exe src\\weather_app\\main.py
用法（验证）:  ... main.py --screenshot <out.png> [--city 北京]   （配合 QT_QPA_PLATFORM=offscreen）
"""
import json
import os
import sys
import time

_PROF_T0 = time.perf_counter()


def _prof(tag: str) -> None:
    """启动/运行性能打点：仅在 WEATHER_PROFILE=1 时输出，正常使用零开销。"""
    if os.environ.get("WEATHER_PROFILE"):
        print("[prof] %-16s %7.0f ms" % (tag, (time.perf_counter() - _PROF_T0) * 1000), flush=True)


_here = os.path.dirname(os.path.abspath(__file__))
_src = os.path.dirname(_here)
if _src not in sys.path:
    sys.path.insert(0, _src)

from PySide6.QtCore import Q_ARG, QCoreApplication, QMetaObject, QObject, QRect, QTimer, Qt, QUrl, Slot  # noqa: E402
from PySide6.QtGui import QFont, QGuiApplication, QIcon  # noqa: E402
from PySide6.QtNetwork import QLocalServer, QLocalSocket  # noqa: E402
from PySide6.QtQml import QQmlApplicationEngine  # noqa: E402

from weather_app import config, i18n  # noqa: E402
from weather_app.app import Backend  # noqa: E402


def _single_instance_name() -> str:
    """当前用户独占的命名管道名（ASCII，避免中文管道名问题）。"""
    import hashlib
    u = (os.environ.get("USERNAME") or "user").lower()
    return "weather-app-single-" + hashlib.md5(u.encode("utf-8")).hexdigest()[:10]


_SINGLE_HOLDER: dict = {}


def _acquire_single_mutex() -> bool:
    """用内核命名互斥体做单实例判定（Windows 上是原子的，没有管道那种竞态）。

    返回 True = 本进程是唯一实例，继续启动；
    返回 False = 已有实例（可能还在初始化），本进程应唤起它后退出。
    互斥体句柄保存在模块级 dict 里，进程存活期间不释放；进程退出时由内核回收。
    """
    if sys.platform != "win32":
        return True
    try:
        import ctypes

        k32 = ctypes.windll.kernel32
        name = "Local\\" + _single_instance_name()
        k32.CreateMutexW.restype = ctypes.c_void_p
        k32.SetLastError(0)
        h = k32.CreateMutexW(None, False, name)
        if not h:
            return True
        # ERROR_ALREADY_EXISTS = 183
        if k32.GetLastError() == 183:
            k32.CloseHandle(ctypes.c_void_p(h))
            return False
        _SINGLE_HOLDER["mutex"] = h
        return True
    except Exception:  # noqa: BLE001
        # 拿不到互斥体就当唯一实例，宁可多开也不要打不开
        return True


def _win32_find_window(hint: str) -> int:
    """按标题关键字找可见顶层窗口（回传句柄失败时的兜底）。"""
    try:
        import ctypes
        from ctypes import wintypes
        u32 = ctypes.windll.user32
        found = []
        proc = ctypes.WINFUNCTYPE(ctypes.c_bool, wintypes.HWND, wintypes.LPARAM)

        def cb(h, _l):
            if u32.IsWindowVisible(h):
                n = u32.GetWindowTextLengthW(h)
                if n > 0:
                    buf = ctypes.create_unicode_buffer(n + 1)
                    u32.GetWindowTextW(h, buf, n + 1)
                    if hint in buf.value:
                        found.append(int(h))
                        return False
            return True

        u32.EnumWindows(proc(cb), 0)
        return found[0] if found else 0
    except Exception:  # noqa: BLE001
        return 0


def _win32_foreground(hwnd: int) -> None:
    """把指定窗口恢复并置前。调用方应是刚被用户点击启动的进程（持有前台权限），
    否则 Windows 会拒绝 SetForegroundWindow。"""
    try:
        import ctypes
        from ctypes import wintypes
        u32 = ctypes.windll.user32
        h = wintypes.HWND(hwnd)
        if u32.IsIconic(h):
            u32.ShowWindow(h, 9)  # SW_RESTORE
        else:
            u32.ShowWindow(h, 5)  # SW_SHOW
        if u32.GetForegroundWindow() == h:
            return
        u32.SetForegroundWindow(h)
        if u32.GetForegroundWindow() == h:
            return
        # 前台锁仍拒绝时，临时附加到当前前台线程的输入队列再抢一次
        fg = u32.GetForegroundWindow()
        fpid = wintypes.DWORD()
        t_fg = u32.GetWindowThreadProcessId(fg, ctypes.byref(fpid))
        oid = wintypes.DWORD()
        t_own = u32.GetWindowThreadProcessId(h, ctypes.byref(oid))
        if t_fg and t_own:
            u32.AttachThreadInput(t_fg, t_own, True)
            u32.SetForegroundWindow(h)
            u32.AttachThreadInput(t_fg, t_own, False)
        if u32.GetForegroundWindow() == h:
            return
        try:
            u32.SwitchToThisWindow(h, True)
        except Exception:  # noqa: BLE001
            pass
    except Exception:  # noqa: BLE001
        pass


def _raise_existing_instance(name: str) -> bool:
    """已有实例在跑就通知它前置窗口，返回 True（本次启动应立即退出）。
    已存在实例会把自身窗口句柄回传，由本进程（持有前台权限）完成置前。"""
    sock = QLocalSocket()
    sock.connectToServer(name)
    ok = sock.waitForConnected(3000)
    if os.environ.get("WEATHER_SINGLE_DEBUG"):
        print(f"[single] connect name={name} ok={ok} err={sock.errorString()}", flush=True)
    if not ok:
        sock.abort()
        return False
    hwnd = 0
    try:
        sock.write(b"raise")
        sock.flush()
        sock.waitForBytesWritten(1500)
        if sock.waitForReadyRead(2500):
            raw = bytes(sock.readAll().data()).decode("ascii", "ignore").strip()
            hwnd = int(raw) if raw.isdigit() else 0
    except Exception:  # noqa: BLE001
        hwnd = 0
    finally:
        sock.abort()
    if os.environ.get("WEATHER_SINGLE_DEBUG"):
        print(f"[single] existing hwnd={hwnd}", flush=True)
    if sys.platform == "win32":
        target = hwnd
        if target <= 0:
            target = _win32_find_window(config.APP_TITLE or "天气")
            if os.environ.get("WEATHER_SINGLE_DEBUG"):
                print(f"[single] fallback find window={target}", flush=True)
        if target > 0:
            _win32_foreground(target)
    return True


def _activate_window(win) -> None:
    """本进程内恢复窗口（最小化 → 还原）；置前由新实例完成，见 _win32_foreground。"""
    if sys.platform == "win32":
        try:
            import ctypes
            hwnd = int(win.winId())
            if hwnd and ctypes.windll.user32.IsIconic(hwnd):
                ctypes.windll.user32.ShowWindow(hwnd, 9)  # SW_RESTORE
            return
        except Exception:  # noqa: BLE001
            pass
    try:
        if win.windowState() & Qt.WindowState.WindowMinimized:
            win.setWindowState(Qt.WindowState.WindowNoState)
        win.show()
        win.raise_()
    except Exception:  # noqa: BLE001
        pass


def _serve_single_instance(app, name: str, holder: dict):
    """注册命名管道监听；返回 None 表示已被别的实例抢先（本次应退出）。
    holder 里保存当前窗口引用——界面重建（切换语言）后窗口对象会换新，监听回调要跟着走。

    注意：这里不能像以前那样无条件 removeServer。进程刚启动的一两秒里用户连点，
    会拉起第二份；第二份若把管道删掉，第一份的监听就失效，而 Windows 命名管道
    又允许多个进程各自建同名实例，结果就是真的开出多个窗口。
    实例归属已由内核互斥体 _acquire_single_mutex() 判定，走到这里的只有唯一实例，
    所以只在 listen 真失败时才清理一次残留管道重试。"""
    srv = QLocalServer(app)

    def _on_connection():
        win = holder.get("win")
        while srv.hasPendingConnections():
            conn = srv.nextPendingConnection()
            if conn is None:
                break
            try:
                conn.waitForReadyRead(500)
                conn.readAll()
                # 回传窗口句柄：新实例有前台权限，由它完成置前
                hwnd = 0
                try:
                    hwnd = int(win.winId()) if win is not None else 0
                except Exception:  # noqa: BLE001
                    hwnd = 0
                conn.write(str(hwnd).encode("ascii"))
                conn.flush()
                conn.waitForBytesWritten(800)
                conn.disconnectFromServer()
                conn.deleteLater()
            except Exception:  # noqa: BLE001
                pass
        if os.environ.get("WEATHER_SINGLE_DEBUG"):
            print("[single] got raise request -> activate window", flush=True)
        if win is not None:
            _activate_window(win)

    srv.newConnection.connect(_on_connection)
    ok = srv.listen(name)
    if not ok:
        # 上次异常退出留下的死管道：清掉再试一次
        QLocalServer.removeServer(name)
        ok = srv.listen(name)
    if os.environ.get("WEATHER_SINGLE_DEBUG"):
        print(f"[single] listen name={name} ok={ok} full={srv.fullServerName()} err={srv.errorString()}",
              flush=True)
    if not ok:
        return None
    return srv



def _args():
    argv = sys.argv
    out, city = None, ""
    if "--screenshot" in argv:
        i = argv.index("--screenshot")
        if i + 1 < len(argv):
            out = argv[i + 1]
    if "--city" in argv:
        j = argv.index("--city")
        if j + 1 < len(argv):
            city = argv[j + 1]
    return out, city


def _ensure_fonts(app) -> None:
    """显式加载系统 CJK 字体，避免字体数据库为空时中文渲染成豆腐块。
    同时加载 Light 字重（msyhl.ttc）：大温度用了 Font.Light，缺这个字重时
    Qt 会回退到别的字体面，极端情况下会取到错误的字形（表现为"Â°"之类乱码）。"""
    from PySide6.QtGui import QFontDatabase

    for p in (r"C:\Windows\Fonts\msyh.ttc",
              r"C:\Windows\Fonts\msyhbd.ttc",
              r"C:\Windows\Fonts\msyhl.ttc"):
        if os.path.exists(p):
            QFontDatabase.addApplicationFont(p)
    f = QFont("Microsoft YaHei UI", 10)
    f.setStyleStrategy(QFont.PreferAntialias)
    app.setFont(f)


def _fix_win32_window(win) -> None:
    """无边框窗口补原生样式（Windows）：
    WS_MINIMIZEBOX/WS_MAXIMIZEBOX —— 任务栏点击可恢复/切换最小化；
    WS_EX_APPWINDOW —— 任务栏按钮稳定存在、点击可前置/后置。
    仅在真实窗口（非 offscreen 截图）下执行。"""
    if sys.platform != "win32" or os.environ.get("QT_QPA_PLATFORM") == "offscreen":
        return
    try:
        import ctypes

        u32 = ctypes.windll.user32
        GWL_STYLE, GWL_EXSTYLE = -16, -20
        WS_MINIMIZEBOX, WS_MAXIMIZEBOX = 0x20000, 0x10000
        WS_EX_APPWINDOW = 0x40000
        SWP_NOMOVE, SWP_NOSIZE, SWP_NOZORDER, SWP_FRAMECHANGED = 0x2, 0x1, 0x4, 0x20
        hwnd = int(win.winId())
        style = u32.GetWindowLongW(hwnd, GWL_STYLE) | WS_MINIMIZEBOX | WS_MAXIMIZEBOX
        u32.SetWindowLongW(hwnd, GWL_STYLE, style)
        ex = u32.GetWindowLongW(hwnd, GWL_EXSTYLE) | WS_EX_APPWINDOW
        u32.SetWindowLongW(hwnd, GWL_EXSTYLE, ex)
        u32.SetWindowPos(hwnd, 0, 0, 0, 0, 0,
                         SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_FRAMECHANGED)
    except Exception:  # noqa: BLE001
        pass


class _Translator(QObject):
    """给独立 QML 组件用的全局翻译入口（等价于 main.qml 里的 tr()）。"""

    @Slot(str, result=str)
    def tr(self, text: str) -> str:
        try:
            return i18n.tr(str(text))
        except Exception:  # noqa: BLE001
            return str(text)


def _install_tray(app, holder: dict):
    """系统托盘图标：单击/双击把主窗口叫回来。
    托盘图标不依赖 QMenu，所以 QGuiApplication 下也能用。"""
    if sys.platform != "win32" or os.environ.get("QT_QPA_PLATFORM") == "offscreen":
        return None
    try:
        from PySide6.QtWidgets import QSystemTrayIcon
    except Exception:  # noqa: BLE001
        print("tray: QtWidgets 不可用，跳过托盘", flush=True)
        return None
    icon_path = os.path.join(config.assets_dir(), "appicon", "app_icon.ico")
    if not os.path.exists(icon_path):
        return None
    try:
        tray = QSystemTrayIcon(QIcon(icon_path), app)
        tray.setToolTip(config.APP_TITLE)
        tray.setVisible(True)

        def _on_activated(reason):
            try:
                win = holder.get("win")
                # 右键：弹自绘菜单（显示主界面 / 小组件开关 / 设置 / 退出）
                if reason == QSystemTrayIcon.ActivationReason.Context:
                    if win is not None and sys.platform == "win32":
                        from PySide6.QtGui import QCursor
                        p = QCursor.pos()
                        be = holder.get("backend")
                        if be is not None:
                            be.trayMenuRequested.emit(p.x(), p.y())
                    return
                if reason in (QSystemTrayIcon.ActivationReason.Trigger,
                              QSystemTrayIcon.ActivationReason.DoubleClick):
                    if win is not None:
                        win.showNormal()
                        win.raise_()
                        win.requestActivate()
                        QTimer.singleShot(0, lambda: _fix_win32_window(win))
            except Exception as e:  # noqa: BLE001
                print("tray activate failed:", e, flush=True)

        tray.activated.connect(_on_activated)
        holder["tray"] = tray
        print("tray: 已创建", flush=True)
        return tray
    except Exception as e:  # noqa: BLE001
        print("tray: 创建失败", e, flush=True)
        return None


def _build_ui(backend, cfg: dict):
    """创建 QML 引擎并加载主界面，返回 (engine, rootWindow)。"""
    engine = QQmlApplicationEngine()
    ctx = engine.rootContext()
    ctx.setContextProperty("backend", backend)
    # 组件里（GlassTextField 之类）拿不到 root 上的 tr()，单独给一个全局翻译入口
    ctx.setContextProperty("qstr", _Translator())
    ctx.setContextProperty("res", config.assets_dir())
    ctx.setContextProperty("appTitle", i18n.tr(config.APP_TITLE))
    ctx.setContextProperty("initialTheme", cfg.get("theme", "dark"))
    ctx.setContextProperty("initialTempUnit", cfg.get("temp_unit", "C"))
    ctx.setContextProperty("initialAnimLevel", cfg.get("anim_level", "full"))
    ctx.setContextProperty("initialBgMotion", bool(cfg.get("bg_motion", True)))
    ctx.setContextProperty("initialHoverBrightness", cfg.get("hover_brightness", 1.0))
    ctx.setContextProperty("initialGlassRefraction", cfg.get("glass_refraction", 20.0))
    ctx.setContextProperty("initialGlassFloat", bool(cfg.get("glass_float", True)))
    ctx.setContextProperty("initialMouseFollow", bool(cfg.get("mouse_follow", True)))
    ctx.setContextProperty(
        "initialGlassLayout", json.dumps(cfg.get("glass_layout") or {}, ensure_ascii=False))
    # 关闭行为 / 桌面小组件
    ctx.setContextProperty("initialCloseAction", str(cfg.get("close_action") or "ask"))
    # 主窗口上次是不是最大化：重启后按这个恢复，不再每次掉回 1260×860
    ctx.setContextProperty("initialMaximized", bool(cfg.get("win_maximized", True)))
    ctx.setContextProperty("initialWidgetEnabled", bool(cfg.get("widget_enabled", False)))
    ctx.setContextProperty(
        "initialWidgetPos", json.dumps(cfg.get("widget_pos") or [], ensure_ascii=False))
    # 玻璃背景纹理缩放：1.0 = 全分辨率（最清晰、最费），0.6 = 更省 GPU
    try:
        ctx.setContextProperty("perfTexScale",
                               float(os.environ.get("WEATHER_GLASS_SCALE") or 0.75))
    except (TypeError, ValueError):
        ctx.setContextProperty("perfTexScale", 0.75)
    ctx.setContextProperty("perfGlassLive",
                           os.environ.get("WEATHER_GLASS_LIVE", "1") != "0")

    ui = os.path.join(config.ui_dir(), "main.qml")
    engine.load(QUrl.fromLocalFile(ui))
    roots = engine.rootObjects()
    return engine, (roots[0] if roots else None)


def _install_diag(backend, win) -> None:
    """WEATHER_PROFILE=1 时的运行诊断：帧率、UI 事件循环卡顿、首屏数据耗时。"""
    frames = {"n": 0, "stall": 0, "maxgap": 0.0}

    def _on_frame():
        frames["n"] += 1

    try:
        win.frameSwapped.connect(_on_frame)
    except Exception:  # noqa: BLE001
        pass

    state = {"last": time.perf_counter()}

    def _tick():
        now = time.perf_counter()
        gap = (now - state["last"]) * 1000.0
        state["last"] = now
        if gap > 300:
            frames["stall"] += 1
            frames["maxgap"] = max(frames["maxgap"], gap)
            print("[prof] UI stall %6.0f ms" % gap, flush=True)

    timer = QTimer(win)
    timer.setInterval(100)
    timer.timeout.connect(_tick)
    timer.start()

    def _report():
        props = []
        for k in ("loading", "glassLive", "hasData", "solarElev", "theme"):
            try:
                props.append("%s=%s" % (k, win.property(k)))
            except Exception:  # noqa: BLE001
                pass
        print("[prof] frames/2s=%d  stalls=%d  maxgap=%.0fms  | %s"
              % (frames["n"], frames["stall"], frames["maxgap"], " ".join(props)), flush=True)
        frames["n"] = 0

    for _i in range(1, 6):
        QTimer.singleShot(_i * 2000, _report)

    try:
        backend.dataLoaded.connect(lambda _d: _prof("first-data"))
    except Exception:  # noqa: BLE001
        pass


def _install_language_switch(backend, holder: dict, icon_path: str) -> None:
    """语言变更后重建界面：比逐条 retranslate 更彻底，也不会残留旧绑定。"""
    def _rebuild(_code):
        def _do():
            old = holder.get("win")
            maxed = True
            try:
                maxed = bool(old.windowState() & Qt.WindowState.WindowMaximized) if old else True
            except Exception:  # noqa: BLE001
                maxed = True
            try:
                if old is not None:
                    old.close()
                    old.deleteLater()
            except Exception:  # noqa: BLE001
                pass
            try:
                eng2, win2 = _build_ui(backend, config.load_config())
            except Exception as e:  # noqa: BLE001
                print("rebuild ui failed:", e, flush=True)
                return
            if win2 is None:
                return
            holder["win"] = win2
            holder.setdefault("engines", []).append(eng2)
            if icon_path and os.path.exists(icon_path):
                win2.icon = QIcon(icon_path)
            if maxed:
                win2.showMaximized()
            else:
                win2.show()
            QTimer.singleShot(0, lambda: _fix_win32_window(win2))
            # 新界面是空白的，立刻按上次查询重新拉数据（有缓存会秒开）
            QTimer.singleShot(50, lambda: backend.request(getattr(backend, "_last_query", "") or ""))
        QTimer.singleShot(220, _do)

    backend.languageChanged.connect(_rebuild)


def main() -> int:
    _prof("main-enter")
    out, city = _args()

    # 控制台日志统一 UTF-8：否则 Windows 默认代码页会把中文报告打成乱码
    try:
        sys.stdout.reconfigure(encoding="utf-8")
        sys.stderr.reconfigure(encoding="utf-8")
    except Exception:
        pass

    # 非原生控件样式：允许 TextField 自定义背景
    os.environ.setdefault("QT_QUICK_CONTROLS_STYLE", "Basic")
    if out:
        # 截图验证模式强制离屏渲染：不依赖桌面 GPU 窗口，抓图最稳定
        os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")

    QGuiApplication.setHighDpiScaleFactorRoundingPolicy(
        Qt.HighDpiScaleFactorRoundingPolicy.PassThrough)
    app = QGuiApplication(sys.argv)
    app.setApplicationName(config.APP_NAME)
    app.setApplicationDisplayName(config.APP_TITLE)
    _prof("qapp")

    # 单实例：内核命名互斥体（原子操作，没有"检查→占用"之间的空窗）。
    # 抢不到说明已有实例——可能就是上一秒连点拉起、此刻还在初始化的那一份，
    # 所以先重试唤起它，等它把管道建好后正前置前，然后本进程直接退出。
    single_name = _single_instance_name()
    if not out:
        if not _acquire_single_mutex():
            import time as _time

            deadline = _time.time() + 12.0
            while _time.time() < deadline:
                if _raise_existing_instance(single_name):
                    return 0
                _time.sleep(0.25)
            return 0
        if _raise_existing_instance(single_name):
            return 0
    _prof("single-check")

    _ensure_fonts(app)
    _prof("fonts")

    icon_path = os.path.join(config.assets_dir(), "appicon", "app_icon.ico")
    if os.path.exists(icon_path):
        app.setWindowIcon(QIcon(icon_path))

    cfg = config.load_config()
    config.ensure_template_config()

    # 多语言：先按配置装词典，标题与界面文案都依赖当前语言
    i18n.load()
    i18n.set_language(cfg.get("language"))
    _prof("config+i18n")

    backend = Backend(cfg)
    _prof("backend")
    engine, win = _build_ui(backend, cfg)
    _prof("qml-load")
    if win is None:
        return 1
    if os.path.exists(icon_path):
        win.icon = QIcon(icon_path)

    # 真实窗口抓图（验证 GPU 玻璃效果用；离屏平台没有 RHI，抓不到玻璃）
    grab_real = None
    if "--grab-real" in sys.argv:
        j = sys.argv.index("--grab-real")
        if j + 1 < len(sys.argv):
            grab_real = sys.argv[j + 1]
    if grab_real:
        win.showMaximized()
        QTimer.singleShot(1200, lambda: backend.request(city))
        QTimer.singleShot(6000, lambda: QMetaObject.invokeMethod(
            win, "grabRequested", Qt.ConnectionType.DirectConnection, Q_ARG(str, grab_real)))
        QTimer.singleShot(8200, app.quit)
        return app.exec()

    if not out:
        # 真实窗口：启动直接最大化（无边框窗口原生任务栏样式修复：最小化恢复 / 任务栏点击）
        holder = {"win": win, "engines": [engine], "backend": backend}
        server = _serve_single_instance(app, single_name, holder)
        if server is None:
            # 竞态兜底：几乎同时启动的另一份已先抢到管道，本份静默退出
            return 0

        _install_language_switch(backend, holder, icon_path)
        # 小组件用 system region 裁掉多余透明区，需要拿到主窗口句柄来 SetWindowRgn
        backend._win = win
        # 关到托盘后即使主窗口/小组件都不可见也不能退出进程
        app.setQuitOnLastWindowClosed(False)
        _install_tray(app, holder)
        if os.environ.get("WEATHER_PROFILE"):
            _install_diag(backend, win)
        # 按上次退出时的窗口状态打开：最大化就最大化，否则回到窗口态
        if bool(cfg.get("win_maximized", True)):
            win.showMaximized()
        else:
            win.show()
        _prof("show")
        QTimer.singleShot(0, lambda: _fix_win32_window(win))
        return app.exec()

    if out:
        # 截图模式：普通尺寸窗口（grabToImage 需要已 show 的窗口，保持 1260x860）
        win.show()
        app.processEvents()
        import time
        state = {"done": False}

        def _loaded(_d):
            state["done"] = True

        def _err(_m):
            state["done"] = True

        backend.dataLoaded.connect(_loaded)
        backend.errorOccurred.connect(_err)
        backend.request(city)
        deadline = time.time() + 40
        while not state["done"] and time.time() < deadline:
            app.processEvents()
            time.sleep(0.05)
        app.processEvents()
        for _ in range(12):  # 等渲染稳定
            app.processEvents()
            time.sleep(0.2)
        if "--cand" in sys.argv:
            # 候选栏截图验证：强制显示 + 注入输入文本触发 onTextChanged
            win.setProperty("suggTest", True)
            sf = win.findChild(QObject, "searchField")
            if sf:
                sf.setProperty("text", "北")
                for _ in range(6):
                    app.processEvents()
                    time.sleep(0.1)
        if "--region" in sys.argv:
            # 地区选择面板截图验证：直接打开；可选 --pick 省号,市号,区号 预选三级
            rp = win.findChild(QObject, "regionPicker")
            if rp:
                rp.setProperty("opened", True)
                pick = ""
                if "--pick" in sys.argv:
                    j = sys.argv.index("--pick")
                    if j + 1 < len(sys.argv):
                        pick = sys.argv[j + 1]
                if pick:
                    parts = (pick.split(",") + ["", "", ""])[:3]
                    for _ in range(8):
                        app.processEvents()
                        time.sleep(0.08)
                    if parts[0]:
                        rp.setProperty("provIdx", int(parts[0]))
                    for _ in range(6):
                        app.processEvents()
                        time.sleep(0.08)
                    if parts[1]:
                        rp.setProperty("cityIdx", int(parts[1]))
                    if parts[2]:
                        rp.setProperty("areaIdx", int(parts[2]))
                for _ in range(10):
                    app.processEvents()
                    time.sleep(0.1)
        if "--settings" in sys.argv:
            # 设置页截图验证：--settings <general|data|widget|anim|ai|about> [--dump-geo]
            sp = win.findChild(QObject, "settingsPanel")
            page = "general"
            k = sys.argv.index("--settings")
            if k + 1 < len(sys.argv) and not sys.argv[k + 1].startswith("--"):
                page = sys.argv[k + 1]
            if sp:
                QMetaObject.invokeMethod(sp, "open", Qt.ConnectionType.DirectConnection)
                for _ in range(10):
                    app.processEvents()
                    time.sleep(0.1)
                sp.setProperty("page", page)
                for _ in range(14):
                    app.processEvents()
                    time.sleep(0.12)
                print("[set] _open=%s visible=%s opacity=%.2f page=%s" % (
                    sp.property("_open"), sp.property("visible"),
                    sp.property("opacity"), sp.property("page")))
                if "--dump-geo" in sys.argv:
                    for nm in ("glassInfo", "aiIntro", "aboutText", "fbCol"):
                        o = win.findChild(QObject, nm)
                        if o is None:
                            print("[geo]", nm, "not found")
                            continue
                        print("[geo] %-10s x=%.0f w=%.0f parentW=%.0f  text w=%.0f" % (
                            nm, o.property("x"), o.property("width"), o.parent().property("width"),
                            (o.findChildren(QObject) or [None])[1].property("width")
                            if len(o.findChildren(QObject)) > 1 else -1))
                try:
                    if os.path.exists(out):
                        os.remove(out)
                    _img = win.grabWindow()
                    _img.save(out)
                    print("screenshot saved:", out)
                    return 0
                except Exception as _e:  # noqa: BLE001
                    print("panel grab failed:", _e)

        try:
            if os.path.exists(out):
                os.remove(out)
            if "--grab-at" in sys.argv:
                yy = int(sys.argv[sys.argv.index("--grab-at") + 1])
                QMetaObject.invokeMethod(win, "grabAtRequested", Qt.ConnectionType.DirectConnection,
                                         Q_ARG(str, out), Q_ARG(int, yy))
            else:
                sig = "grabFullRequested" if "--grab-full" in sys.argv else "grabRequested"
                QMetaObject.invokeMethod(win, sig, Qt.ConnectionType.DirectConnection,
                                         Q_ARG(str, out))
            for _ in range(500):
                app.processEvents()
                if os.path.exists(out):
                    break
                time.sleep(0.02)
            print("screenshot saved:", out)
            return 0 if os.path.exists(out) else 1
        except Exception as e:  # noqa: BLE001
            print("screenshot failed:", e)
            return 1

    return app.exec()


if __name__ == "__main__":
    sys.exit(main())
