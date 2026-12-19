import QtQuick 2.15
import QtQuick.Controls 2.15
import QtQuick.Layouts 1.15
import QtQuick.Window 2.15

Window {
    id: root
    width: 1260
    height: 860
    minimumWidth: 1160
    minimumHeight: 720
    visible: true
    color: "transparent"
    flags: Qt.Window | Qt.FramelessWindowHint
    title: appTitle

    property var wd: ({})
    // 逐小时 / 15 天单独持有：数据到达时先让主卡、指标卡上屏，列表晚 60ms 再补，
    // 避免"一次 wd 赋值 = 整页重排"卡掉一秒。
    property var hourlyArr: []
    property var dailyArr: []
    // 指标展开卡：expandKey 为空表示没展开；否则是正在放大的磁贴 key
    property string expandKey: ""
    // 正在播放收起动画：期间保留 expandKey / 数据，动画结束才清空
    property bool expandClosing: false
    property string expandTitle: ""
    property string expandUnit: ""
    property string expandValue: ""
    property string expandSub: ""
    property string expandIcon: ""
    property bool loading: false
    property bool hasData: false       // 是否已有可显示数据（缓存或网络）
    property bool settingsOpen: false  // 设置面板是否打开（第二层）
    property bool previewOpen: false   // 背景预览面板是否打开（第二层）
    // AI 天气建议：建议文本与状态只保存在界面，API Key 始终留在 Python 端
    property string aiAdvice: ""
    property string aiError: ""
    property bool aiBusy: false
    property string aiModelName: ""
    property bool aiReady: false
    // 反馈：状态放在界面层，access key 只留在 Python 侧的 config.json
    property bool fbBusy: false
    property bool fbOk: false
    property string fbMsg: ""
    property bool fbReady: false
    property bool bgA: true
    property real dMin: 0
    property real dMax: 40
    readonly property bool maximized: visibility === Window.Maximized
    property bool suggTest: false  // 截图验证用：强制显示候选栏

    // ===== 关闭行为：ask（首次询问）/ tray（收进托盘）/ quit（直接退出）=====
    property string closeAction: (typeof initialCloseAction !== "undefined") ? initialCloseAction : "ask"
    property bool closeAskOpen: false
    property bool bypassClose: false
    // ===== 桌面小组件 =====
    property bool widgetEnabled: (typeof initialWidgetEnabled !== "undefined") ? !!initialWidgetEnabled : false

    onClosing: function (close) {
        if (root.bypassClose)
            return
        // 先不关窗口：等用户在弹出的两个选项里二选一
        close.accepted = false
        if (root.closeAction === "ask") {
            root.closeAskOpen = true
        } else if (root.closeAction === "quit") {
            root.bypassClose = true
            Qt.quit()
        } else {
            root.hideToTray()
        }
    }

    function hideToTray() {
        root.closeAskOpen = false
        root.visible = false
    }

    // 从托盘/小组件唤回主界面：恢复上次的窗口状态（最大化或窗口态）并置前
    function showFromTray() {
        root.visible = true
        if (root.initMaximized || root.lastVis === Window.Maximized)
            root.showMaximized()
        else
            root.showNormal()
        root.raise()
        root.requestActivate()
        restoreFix.start()
    }

    function chooseCloseAction(action) {
        root.closeAction = action
        try { backend.setCloseAction(action) } catch (e) {}
        root.closeAskOpen = false
        if (action === "tray") {
            root.hideToTray()
        } else {
            root.bypassClose = true
            Qt.quit()
        }
    }

    // 动态背景：云层/光线极缓慢漂移（静态模式下完全静止，省 GPU）
    property bool bgMotion: (typeof initialBgMotion !== "undefined") ? !!initialBgMotion : true

    // 刷新时的窗口边缘跑马灯：点击刷新按钮置 1，加载结束后淡回 0
    property real edgeGlowIntensity: 0
    Behavior on edgeGlowIntensity { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }

    // ===== 液态玻璃：整窗背景纹理（供 GlassCard 采样） =====
    property Item glassTexture: bgTex
    property Item glassRoot: bgCapture
    property Item glassFollow: null
    property bool glassLive: false

    // 全局鼠标光源：所有玻璃共用这一个光点，避免每块卡各算各的光
    property vector2d glassMousePos: Qt.vector2d(-1000, -1000)  // bgCapture 坐标系
    property bool glassMouseActive: false
    property real lightBlend: 0   // 0=太阳光，1=鼠标光（Behavior 平滑过渡）
    // 太阳光 → 鼠标光用较长的缓出，避免光斑“啪”地跳出来
    Behavior on lightBlend { NumberAnimation { duration: 360; easing.type: Easing.OutCubic } }
    function updateGlassMouse(pos) {
        glassMousePos = pos
        glassMouseActive = true
        glassMouseRelease.stop()
        lightBlend = (mouseFollow !== false) ? 1 : 0
    }
    // 指针离开玻璃/窗口后稍等再淡出：跨卡片、跨缝隙时不会闪一下
    function scheduleGlassMouseRelease() {
        if (glassMouseActive)
            glassMouseRelease.restart()
    }
    Timer {
        id: glassMouseRelease
        interval: 260
        repeat: false
        onTriggered: {
            glassMouseActive = false
            lightBlend = 0
        }
    }
    // 首帧渲染完再启用玻璃：启动时先画出基础层（渐变+实景图+卡片兜底），
    // 避免第一帧就编译 22 张卡的着色器、抓全屏纹理，把首屏时间拖到 3 秒以上。
    property bool glassReady: false
    // 第二档：1.9s 后放行屏幕外卡片的玻璃，把 20+ 个着色器的创建拆成两批
    property bool glassReadyAll: false
    Timer {
        id: glassWarmup
        interval: 900
        repeat: false
        onTriggered: {
            root.glassReady = true
            root.touchGlass(360)
            glassWarmupAll.start()
        }
    }
    Timer {
        id: glassWarmupAll
        interval: 1000
        repeat: false
        onTriggered: {
            root.glassReadyAll = true
            root.touchGlass(80)
        }
    }

    // 换图 / 改主题 / 背景动画 / 改窗口尺寸后，短暂让背景纹理跟随重抓
    // 多语言：界面里的文案统一写成 tr("简体原文")，由 Python 侧词典翻译；
    // 切换语言时 Python 会重建整个界面，无需在此处理重翻译。
    function tr(text) {
        try { return backend.translate(text) } catch (e) { return text }
    }

    // 地名：中文原样 / 繁体转写 / 英文用拼音。城市、省、国家都走这里。
    function placeName(text) {
        if (!text) return text
        try { return backend.placeText(text) } catch (e) { return text }
    }

    // 读取 AI 是否可用（只返回布尔/模型名，不接触 API Key）
    function refreshAiStatus() {
        try { root.aiReady = backend.aiConfigured() } catch (e) { root.aiReady = false }
        try {
            var s = JSON.parse(backend.getSettings())
            root.aiModelName = s.ai_model || ""
        } catch (e) {
        }
    }

    // holdMs：背景连续变化的时长（默认 1400ms）。首次出玻璃时用短时长，
    // 避免第一张玻璃纹理就连续抓取 1.4 秒全屏，把首屏再拖慢一拍。
    function touchGlass(holdMs) {
        if (!root.glassTexture)
            return
        if (typeof perfGlassLive !== "undefined" && !perfGlassLive)
            return
        if (!root.glassReady)
            return
        root.glassTexture.scheduleUpdate()
        root.glassLive = true
        glassHold.interval = holdMs || 400
        glassHold.restart()
    }

    Timer {
        id: glassHold
        interval: 1400
        repeat: false
        onTriggered: root.glassLive = false
    }

    // ===== 太阳高度角 / 方位（高光与阴影的实时光源方向） =====
    property real solarElev: 0
    property vector2d sunDir: Qt.vector2d(-0.6, -0.8)  // 屏幕空间光源方向（指向光源）
    property real sunLevel: 1.0                       // 太阳光有效强度 0~1
    readonly property color skyTintColor: {
        if (root.light) return "#00000000"
        var e = root.solarElev
        // 白天/黄金时刻不再叠暖色：暖色 alpha 叠在蓝色天空上会发棕，
        // 日出日落时叠在深蓝夜空中会发紫。这里只做中性压暗，色相完全交给实景图。
        if (e >= 0) return "#00000000"
        var k = Math.min(1, -e / 18)
        return Qt.rgba(0.012, 0.030, 0.085, 0.10 + 0.32 * k)
    }
    onSolarElevChanged: root.touchGlass()

    // ===== 窗口状态记忆（修复：最大化→最小化→任务栏恢复 保持最大化） =====
    // 同时把"是否最大化"落到 config：重启后按上次的状态打开（initialMaximized）。
    property bool initMaximized: (typeof initialMaximized !== "undefined") ? !!initialMaximized : true
    property int lastVis: root.initMaximized ? Window.Maximized : Window.Windowed
    property bool wasMin: false             // 是否经过最小化
    property bool _restoring: false         // 防递归
    property rect _windowedGeo: Qt.rect(0, 0, 1260, 860)  // 最大化前的窗口位置/尺寸
    property bool _draggingFromMax: false   // 正在从最大化拖出，避免把最大化尺寸记成窗口尺寸

    function saveWindowedGeo() {
        if (root.visibility === Window.Windowed && !root._draggingFromMax
                && root.width > 0 && root.height > 0) {
            root._windowedGeo = Qt.rect(root.x, root.y, root.width, root.height)
        }
    }

    onXChanged: root.saveWindowedGeo()
    onYChanged: root.saveWindowedGeo()
    onWidthChanged: { root.saveWindowedGeo(); root.touchGlass() }
    onHeightChanged: { root.saveWindowedGeo(); root.touchGlass() }

    // 是否允许把窗口状态写回配置。启动瞬间 Qt 会先报一次 Windowed 再变成 Maximized，
    // 若立刻落盘就会把"上次是最大化"覆盖成 false，下次启动又掉回窗口态。延迟 1.5s 再启用。
    property bool winStateArmed: false
    Timer {
        interval: 1500
        repeat: false
        running: true
        onTriggered: root.winStateArmed = true
    }

    onVisibilityChanged: function (visibility) {
        if (root._restoring) return
        if (visibility === Window.Minimized) {
            root.wasMin = true
            return
        }
        if (root.wasMin) {
            root.wasMin = false
            if (visibility === Window.Windowed && root.lastVis === Window.Maximized) {
                root._restoring = true
                Qt.callLater(function () {
                    root.visibility = Window.Maximized
                    root._restoring = false
                })
            }
        }
        if (visibility !== Window.Minimized) root.lastVis = visibility
        if (visibility === Window.Windowed) root.saveWindowedGeo()
        // 落盘"是否最大化"，下次启动直接恢复
        if (root.winStateArmed && (visibility === Window.Maximized || visibility === Window.Windowed)) {
            try { backend.setWindowMaximized(visibility === Window.Maximized) } catch (e) {}
        }
    }

    // ===== 雨天判定（雨滴动效开关） =====
    readonly property bool isRain: !!(root.wd && root.wd.current &&
        (["rain", "heavy_rain", "showers", "heavy_showers", "drizzle", "freezing",
          "thunder", "thunder_hail"].indexOf(root.wd.current.icon) >= 0))

    // ================= 深浅色主题（v1.1）=================
    property string theme: (typeof initialTheme !== "undefined" && initialTheme) ? initialTheme : "dark"
    readonly property bool light: root.theme === "light"
    onThemeChanged: root.touchGlass()
    property color bgTop: root.light ? "#EDF3FB" : "#1E2E63"
    property color bgMid: root.light ? "#DCE8F4" : "#131F49"
    property color bgBot: root.light ? "#C3D4EA" : "#0B1330"
    property color tMain: root.light ? "#1C2B4A" : "#FFFFFF"
    property color tSub1: root.light ? "#991C2B4A" : "#B8FFFFFF"
    property color tSub2: root.light ? "#8C1C2B4A" : "#A6FFFFFF"
    property color tSub3: root.light ? "#D91C2B4A" : "#D9FFFFFF"
    property color tSub4: root.light ? "#731C2B4A" : "#8CFFFFFF"
    property color tSub5: root.light ? "#A61C2B4A" : "#A6FFFFFF"
    property color tSub6: root.light ? "#BF1C2B4A" : "#BFFFFFFF"
    property color tSub7: root.light ? "#9E1C2B4A" : "#B8FFFFFF"
    property color tDiv: root.light ? "#1F1C2B4A" : "#1FFFFFFF"
    property color tGlass: root.light ? "#38FFFFFF" : "#1AFFFFFF"
    property color tGlassH: root.light ? "#59FFFFFF" : "#33FFFFFF"
    property color tGlassL: root.light ? "#24FFFFFF" : "#0FFFFFFF"
    property color tGlassB: root.light ? "#4DFFFFFF" : "#29FFFFFF"
    property color tGlassFocus: root.light ? "#B31E6FD9" : "#73FFFFFF"
    property color tChromeBd: root.light ? "#40FFFFFF" : "#24FFFFFF"
    property color tChromeBdH: root.light ? "#66FFFFFF" : "#40FFFFFF"
    property color chipBg: root.light ? "#30FFFFFF" : "#14FFFFFF"
    property color chipBd: root.light ? "#52FFFFFF" : "#24FFFFFF"
    property color tBar: root.light ? "#A0E9F1FA" : "#8C0A1428"
    property color tOverlay: root.light ? "#8CE9F1FA" : "#730A1428"
    property color tNote: root.light ? "#C07A00" : "#FFD60A"

    // ===== 温度单位 / 动画强度（设置面板即时生效，启动时由 Python 注入） =====
    property string tempUnit: (typeof initialTempUnit !== "undefined" && initialTempUnit) ? initialTempUnit : "C"
    property string animLevel: (typeof initialAnimLevel !== "undefined" && initialAnimLevel) ? initialAnimLevel : "full"
    property real hoverBrightness: (typeof initialHoverBrightness !== "undefined" && initialHoverBrightness !== null) ? initialHoverBrightness : 1.0
    property real glassRefraction: (typeof initialGlassRefraction !== "undefined" && initialGlassRefraction !== null) ? initialGlassRefraction : 20.0
    property bool glassFloat: (typeof initialGlassFloat !== "undefined") ? !!initialGlassFloat : true
    property bool mouseFollow: (typeof initialMouseFollow !== "undefined") ? !!initialMouseFollow : true
    property var glassLayout: {
        var o = {}
        try {
            o = JSON.parse(typeof initialGlassLayout !== "undefined" && initialGlassLayout
                            ? initialGlassLayout : "{}")
        } catch (e) { o = {} }
        return (o && typeof o === "object") ? o : {}
    }
    property bool glassEdit: false
    onGlassEditChanged: {
        searchField.focus = false
        root.touchGlass()
        if (root.glassEdit) {
            // 编辑时锁住内容区：禁止上下滑动/惯性滚动，避免拖动卡片时页面跟着跑
            content.cancelFlick()
            root.clearGlassSwapHighlight()
            root.captureGlassBases()
            root.showToast(tr("已进入玻璃位置编辑：拖动小卡片互换位置"), "#D91E6FD9", 3200)
        } else {
            for (var i = 0; i < root.glassCards.length; i++) {
                root.glassCards[i].previewDX = 0
                root.glassCards[i].previewDY = 0
                root.glassCards[i].swapTarget = null
                root.glassCards[i].swapHighlight = false
            }
        }
    }
    property bool refreshRequested: false
    property bool refreshFailed: false
    property string pendingQuery: ""

    function convT(v) {
        if (v === null || v === undefined || v === "") return null
        var n = parseFloat(v)
        if (isNaN(n)) return null
        return root.tempUnit === "F" ? n * 9 / 5 + 32 : n
    }
    function fmtT(v, dec) {
        var n = root.convT(v)
        if (n === null) return "--"
        var d = (dec === undefined) ? 1 : dec
        var s = n.toFixed(d)
        if (s.indexOf(".") >= 0) s = s.replace(/0+$/, "").replace(/\.$/, "")
        return s
    }
    function tempText(v, unit) {
        if (root.convT(v) === null) return "--"
        return root.fmtT(v) + (unit === false ? "°" : "°" + root.tempUnit)
    }

    // ===== 指标 / 月相：点击原地放大成 48 小时横卡 =====
    // 再点同一块收起；收起动画播完由 expandCard.closed 清空 expandKey
    function expandMetric(key, title, unit, value, sub, iconKey, src) {
        if (root.expandKey === key) {
            root.closeExpand()
            return
        }
        var wasOpen = expandCard.open
        root.expandTitle = title
        root.expandUnit = unit
        root.expandValue = value
        root.expandSub = sub
        root.expandIcon = iconKey
        if (!wasOpen && src) {
            var p = src.mapToItem(metricHost, 0, 0)
            expandCard.seed(p.x, p.y, src.width, src.height)
        }
        root.expandClosing = false
        root.expandKey = key
        expandCard.open = true
    }

    function closeExpand() {
        if (root.expandKey === "" || root.expandClosing)
            return
        root.expandClosing = true
        expandAutoCloseTimer.stop()
        expandCard.open = false
    }

    // 逐小时序列（固定 48 小时）：字段直接取 aggregate.py 产出的 hourly 项
    function buildSeries(key) {
        if (key === "")
            return []
        if (key === "m_moon")
            return moonCard.hourlySeries(48)

        var src = root.hourlyArr || []
        var out = []
        for (var i = 0; i < src.length && out.length < 48; i++) {
            var it = src[i] || {}
            var v = null
            if (key === "m_thermo") v = it.feels
            else if (key === "m_humidity") v = it.humidity
            else if (key === "m_pressure") v = it.pressure
            else if (key === "m_visibility") v = it.vis
            else if (key === "m_winddir") v = it.wind
            else if (key === "m_gust") v = it.gust
            else if (key === "m_uv") v = it.uv
            else if (key === "m_precip") v = it.precip
            out.push({ "t": it.time || "--:--", "v": (v === null || v === undefined) ? null : v })
        }
        return out
    }

    // ===== 文本框右键菜单（Win11 风格，全窗口共用一份） =====
    // 任意 TextField / TextInput / TextEdit 右键时调 root.showTextMenu(target, x, y)
    function showTextMenu(field, gx, gy) {
        textMenu.popupFor(field, gx, gy)
    }

    // ===== 刷新反馈 / 设置保存 / 玻璃位置编辑 =====
    function showToast(msg, color, ms) {
        toastText.text = msg || ""
        toast.color = color || "#D9DC3C3C"
        toastTimer.interval = ms || 3800
        toastTimer.restart()
    }

    function manualRequest(q) {
        searchField.focus = false
        root.pendingQuery = q || ""
        root.refreshRequested = true
        root.refreshFailed = false
        if (q)
            root.showToast(tr("正在搜索「{q}」…").replace("{q}", q), "#D91E6FD9", 6000)
        else
            root.showToast(tr("正在刷新天气数据…"), "#D91E6FD9", 6000)
        backend.request(q || "")
    }

    function fmtUpdated(meta) {
        if (!meta) return ""
        if (meta.fetched_at) return meta.fetched_at
        var s = meta.updated_full || meta.updated || ""
        if (s.length >= 16) return s.substring(5, 16).replace("T", " ")
        return s
    }

    // 滚动时逐帧同步玻璃卡片取景（mapToItem 很便宜，不重抓纹理）
    function syncGlassNow() {
        for (var i = 0; i < root.glassCards.length; i++) {
            var c = root.glassCards[i]
            if (c && c.refreshPos) c.refreshPos()
        }
    }

    function updateCardLayout(key, dx, dy) {
        var o = {}
        for (var k in root.glassLayout)
            o[k] = root.glassLayout[k]
        o[key] = [Math.round(dx * 10) / 10, Math.round(dy * 10) / 10]
        root.glassLayout = o
        try { backend.saveGlassLayout(JSON.stringify(o)) } catch (e) {}
    }

    function resetGlassLayout() {
        root.glassLayout = ({})
        try { backend.saveGlassLayout("{}") } catch (e) {}
        for (var i = 0; i < root.glassCards.length; i++) {
            var c = root.glassCards[i]
            c.previewDX = 0
            c.previewDY = 0
            c.editDX = 0
            c.editDY = 0
            c.swapTarget = null
            c.swapHighlight = false
        }
        root.showToast(tr("已恢复玻璃卡片的默认位置"), "#D910B981", 2400)
    }

    // ===== iOS 风格槽位互换：拖动时其他卡不动，松手后两张卡平滑交换槽位 =====
    property var glassCards: []
    function registerGlassCard(card) {
        if (card && card.layoutKey && root.glassCards.indexOf(card) < 0)
            root.glassCards.push(card)
    }
    function glassVisualCenter(c) {
        if (!c || !bgCapture) return Qt.point(0, 0)
        var p = c.mapToItem(bgCapture, c.width / 2, c.height / 2)
        return Qt.point(p.x, p.y)
    }
    // 布局基准中心：从父级坐标映射，刻意绕开卡片自身的 Translate/scale，
    // 这样即使上一轮交换动画还没结束，基准也不会被动画中的位置污染。
    function glassBaseCenter(c) {
        if (!c || !c.parent || !bgCapture) return Qt.point(0, 0)
        var p = c.parent.mapToItem(bgCapture, c.x + c.width / 2, c.y + c.height / 2)
        return Qt.point(p.x, p.y)
    }
    function glassOverlap(a, b) {
        var ca = glassVisualCenter(a)
        var cb = glassVisualCenter(b)
        return Math.abs(ca.x - cb.x) < (a.width + b.width) * 0.50 &&
               Math.abs(ca.y - cb.y) < (a.height + b.height) * 0.50
    }
    // iOS 式槽位判定：拖动中实时找离指针最近的槽位（含自己的起始槽位）。
    // 拖到自己槽位附近 → 不交换；拖到别的卡上 → 高亮该卡，松手后两张卡互换。
    // 其他卡片全程不动，彻底避免闪烁与连锁错位。
    function findGlassSwapTarget(dragged) {
        if (!dragged) return
        dragged.swapTarget = null
        var best = null
        var bestD = 1e12
        var dc = glassVisualCenter(dragged)
        for (var i = 0; i < root.glassCards.length; i++) {
            var o = root.glassCards[i]
            if (!o.layoutKey || !o.visible) continue
            if (o.parent !== dragged.parent) continue
            if (Math.abs(o.width - dragged.width) > 40 ||
                    Math.abs(o.height - dragged.height) > 40) continue
            var oc
            if (o === dragged) {
                // 自己的起始槽位：按下时的视觉中心（不是布局基准，可能已被上次交换偏移）
                oc = dragged.dragStartVisual
                if (oc.x === 0 && oc.y === 0) {
                    oc = dragged.baseVisualReady
                         ? Qt.point(dragged.baseVisual.x + dragged.dragStartOffset.x,
                                    dragged.baseVisual.y + dragged.dragStartOffset.y)
                         : glassVisualCenter(o)
                }
            } else {
                oc = o.baseVisualReady
                     ? Qt.point(o.baseVisual.x + o.editDX, o.baseVisual.y + o.editDY)
                     : glassVisualCenter(o)
            }
            var dx = oc.x - dc.x
            var dy = oc.y - dc.y
            var d = dx * dx + dy * dy
            if (d < bestD) { bestD = d; best = o }
        }
        if (best && best !== dragged) {
            dragged.swapTarget = best
            dragged.swapTargetBase = best.baseVisualReady ? best.baseVisual : glassBaseCenter(best)
        }
        // 只高亮最近槽位，其他卡片保持原位；同一目标重复赋值不会触发重绘
        for (var j = 0; j < root.glassCards.length; j++) {
            var c = root.glassCards[j]
            c.swapHighlight = (c === dragged.swapTarget)
        }
    }
    function clearGlassSwapHighlight() {
        for (var i = 0; i < root.glassCards.length; i++) {
            root.glassCards[i].swapHighlight = false
            root.glassCards[i].swapTarget = null
        }
    }
    // 编辑开始/每次按下时刷新所有卡的布局基准：中途滚动过页面也能准确互换
    function captureGlassBases() {
        for (var i = 0; i < root.glassCards.length; i++) {
            var c = root.glassCards[i]
            if (!c || c.dragging) continue
            c.baseVisual = glassBaseCenter(c)
            c.baseVisualReady = true
        }
    }
    function commitGlassSwap(dragged) {
        var t = dragged.swapTarget
        if (!t) return
        var db = dragged.baseVisualReady ? dragged.baseVisual : glassBaseCenter(dragged)
        var tb = dragged.swapTargetBase
        var so = dragged.dragStartOffset
        var to = Qt.point(t.editDX, t.editDY)
        dragged.editDX = to.x + (tb.x - db.x)
        dragged.editDY = to.y + (tb.y - db.y)
        t.editDX = so.x + (db.x - tb.x)
        t.editDY = so.y + (db.y - tb.y)
        t.previewDX = 0
        t.previewDY = 0
        dragged.swapTarget = null
        root.clearGlassSwapHighlight()
        // 两张卡一次性提交：避免逐张写回时 onGlassLayoutChanged 把另一张重置
        var o = {}
        for (var k in root.glassLayout) o[k] = root.glassLayout[k]
        o[dragged.layoutKey] = [Math.round(dragged.editDX * 10) / 10,
                                Math.round(dragged.editDY * 10) / 10]
        o[t.layoutKey] = [Math.round(t.editDX * 10) / 10,
                          Math.round(t.editDY * 10) / 10]
        root.glassLayout = o
        try { backend.saveGlassLayout(JSON.stringify(o)) } catch (e) {}
    }

    // 非编辑状态下持续记录每张卡的"布局基准中心"（不含任何拖动偏移）
    // 1.2s 一轮即可：只在拖动交换时需要基准，平时窗口稳定，不必 600ms 扫一遍。
    Timer {
        interval: 1200
        repeat: true
        running: true
        onTriggered: {
            if (root.glassEdit) return
            root.captureGlassBases()
        }
    }

    // 天气数据更新 → 背景平滑切换到对应的天气实景图（深色主题）
    onWdChanged: { root.refreshSky(); root.updateSolar() }

    // 太阳高度角变化（每分钟刷新一次，保证背景随真实光照平滑变化）
    Timer {
        interval: 60000
        repeat: true
        running: true
        triggeredOnStart: true
        onTriggered: root.updateSolar()
    }

    // 启动请求：等首帧渲染后再拉数据，避免 QML 还在构建时就开始网络/解析
    Timer {
        id: startupTimer
        interval: 220
        repeat: false
        onTriggered: backend.request("")
    }

    // 列表延后填充：主卡先上屏，逐小时 / 15 天再补（详见 hourlyArr 注释）
    Timer {
        id: listFillTimer
        interval: 60
        repeat: false
        onTriggered: {
            var d = root.wd
            root.hourlyArr = (d && d.hourly) ? d.hourly : []
            root.dailyArr = (d && d.daily) ? d.daily : []
        }
    }

    // 回到顶部：从当前位置平滑过渡到顶部，不做瞬移
    NumberAnimation {
        id: scrollTopAnim
        objectName: "scrollTopAnim"
        target: content
        property: "contentY"
        duration: 460
        easing.type: Easing.OutCubic
    }

    // ===== 展开卡：放大后确保整块落在可视区 =====
    NumberAnimation {
        id: expandScrollAnim
        target: content
        property: "contentY"
        duration: 320
        easing.type: Easing.OutCubic
    }

    Timer {
        id: expandRevealTimer
        interval: 220
        repeat: false
        onTriggered: root.revealExpand()
    }

    function revealExpand() {
        if (root.expandKey === "" || root.expandClosing || !content)
            return
        var p = metricHost.mapToItem(content.contentItem, 0, 0)
        var bottom = p.y + metricHost.height + 16
        if (bottom > content.contentY + content.height) {
            var maxY = Math.max(0, content.contentHeight - content.height)
            expandScrollAnim.stop()
            expandScrollAnim.to = Math.min(maxY, bottom - content.height)
            expandScrollAnim.start()
        }
    }

    onExpandKeyChanged: {
        if (root.expandKey !== "") {
            expandRevealTimer.restart()
            // 展开后 15 秒自动收起，避免一直占着整行高度
            expandAutoCloseTimer.restart()
        } else {
            expandAutoCloseTimer.stop()
        }
    }

    Timer {
        id: expandAutoCloseTimer
        interval: 15000
        repeat: false
        onTriggered: {
            if (root.expandKey !== "" && !root.expandClosing)
                root.closeExpand()
        }
    }

    // ================= 窗口圆角外壳 =================
    Rectangle {
        id: chrome
        anchors.fill: parent
        radius: root.maximized ? 0 : 26
        clip: true
        color: "transparent"
        border.width: root.maximized ? 0 : 1
        border.color: root.tChromeBd

        // 文本框右键菜单（Win11 样式）。放在 chrome 里，坐标与场景坐标一致。
        GlassMenu {
            id: textMenu
            theme: root.theme
        }

        // 全窗口鼠标跟踪：卡片缝隙、标题栏等没有 MouseArea 的地方也能更新光点。
        // passive handler，不抢卡片/按钮的鼠标事件。
        HoverHandler {
            id: glassHover
            blocking: false
            onPointChanged: {
                if (hovered && root.mouseFollow !== false) {
                    root.updateGlassMouse(Qt.vector2d(point.position.x, point.position.y))
                }
            }
            onHoveredChanged: {
                if (!hovered)
                    root.scheduleGlassMouseRelease()
            }
        }

        // ================= 背景捕获层（玻璃卡片只抓这一层，不把前景内容折射进去） =================
        Item {
            id: bgCapture
            anchors.fill: parent

            // ---------- 渐变垫底（启动即时可见，杜绝全透明抽动） ----------
            Rectangle {
                id: bgBase
                anchors.fill: parent
                gradient: Gradient {
                    GradientStop { position: 0.0; color: root.bgTop }
                    GradientStop { position: 0.55; color: root.bgMid }
                    GradientStop { position: 1.0; color: root.bgBot }
                }
            }

            // ---------- 天气实景背景（深色主题：随当前天气状况切换，苹果天气风格；浅色主题隐藏） ----------
            // 照片本身静止 1:1（玻璃采样坐标固定不变）。动态背景（云/阳光/月光/雾/雨丝/雪花分层）已整项下线，
            // 原件与素材一起放在 F:\weather\_临时回收站\动态背景_20261219，要恢复直接搬回并还原 main.qml 这段。
            // 异步解码：启动时先出渐变底，JPEG 在解码线程里完成后再淡入，首帧不再等图片
            Image {
                id: bgImage
                anchors.fill: parent
                source: "file:///" + res.replace(/\\/g, "/") + "/ui/sky/sky_clear.jpg"
                fillMode: Image.PreserveAspectCrop
                smooth: true
                asynchronous: true
                opacity: 0
                visible: !root.light
                onStatusChanged: {
                    if (status == Image.Ready && !root.light) {
                        bgFade.start()
                        root.touchGlass()
                    }
                }
            }
            NumberAnimation {
                id: bgFade
                target: bgImage
                property: "opacity"
                to: 1
                duration: 900
                easing.type: Easing.InOutQuad
                // 淡入结束再抓一帧：玻璃里背景跟着更新，但不用整段 900ms 都连续抓
                onRunningChanged: if (!running) root.touchGlass(60)
            }

            // ---------- 太阳高度色温层（随真实太阳高度角连续变化，深色主题） ----------
            Rectangle {
                id: bgTint
                objectName: "bgTint"
                anchors.fill: parent
                visible: !root.light
                color: root.skyTintColor
                Behavior on color { ColorAnimation { duration: 1200; easing.type: Easing.InOutQuad } }
            }
        }

        // 整窗背景纹理：按 perfTexScale 缩放（1.0 全分辨率最清晰、最费 GPU；0.75 肉眼几乎无差）
        ShaderEffectSource {
            id: bgTex
            z: -10
            sourceItem: bgCapture
            live: root.glassLive
            textureSize: Qt.size(
                Math.max(1, Math.ceil(root.width * (typeof perfTexScale !== "undefined" ? perfTexScale : 1.0))),
                Math.max(1, Math.ceil(root.height * (typeof perfTexScale !== "undefined" ? perfTexScale : 1.0))))
            wrapMode: ShaderEffectSource.ClampToEdge
            smooth: true
            mipmap: true
            visible: true
        }
        // 天气数据更新时，背景平滑淡入到对应的天气实景图（主题切换走 root.refreshSky）
        // 注：onWdChanged 定义在 Window 根级（root.wd 属性处），见文件顶部

        // ================= 顶部栏（可拖拽窗口） =================
        Rectangle {
            id: header
            z: 100  // 提示气泡必须盖在内容区玻璃卡片之上
            height: 62
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            color: "transparent"

            MouseArea {
                anchors.fill: parent
                property point clickPos: "0,0"
                property bool _armed: true

                onPressed: function (mouse) {
                    clickPos = Qt.point(mouse.x, mouse.y)
                    _armed = true
                    searchField.focus = false
                }
                onPositionChanged: function (mouse) {
                    if (!pressed || !_armed) return

                    // 最大化时拖动：先还原到窗口态，再让窗口跟着鼠标走（Windows 原生行为）
                    if (root.maximized) {
                        if (Math.abs(mouse.x - clickPos.x) + Math.abs(mouse.y - clickPos.y) < 8)
                            return
                        var gx = root.x + mouse.x          // 光标在屏幕上的位置
                        var gy = root.y + mouse.y
                        var geo = root._windowedGeo
                        var ww = (geo && geo.width > 200) ? geo.width : 1260
                        var wh = (geo && geo.height > 200) ? geo.height : 860
                        var ratio = Math.max(0.08, Math.min(0.92, gx / Math.max(1, root.width)))
                        var offY = Math.max(10, Math.min(mouse.y, 40))

                        root._draggingFromMax = true
                        root.visibility = Window.Windowed
                        _armed = false
                        Qt.callLater(function () {
                            root.width = ww
                            root.height = wh
                            root.x = Math.round(gx - ww * ratio)
                            root.y = Math.round(gy - offY)
                            // 重新校准拖动基准，让后续移动连续
                            clickPos = Qt.point(root.width * ratio, offY)
                            root._draggingFromMax = false
                            _armed = true
                        })
                        return
                    }

                    root.x += mouse.x - clickPos.x
                    root.y += mouse.y - clickPos.y
                }
                onDoubleClicked: {
                    root.visibility = (root.visibility === Window.Maximized)
                                    ? Window.Windowed : Window.Maximized
                }
            }

            // 标题
            Row {
                id: titleRow
                anchors.left: parent.left
                anchors.leftMargin: 28
                anchors.verticalCenter: parent.verticalCenter
                spacing: 10
                Rectangle {
                    width: 30
                    height: 30
                    radius: 9
                    color: root.tChromeBd
                    border.color: root.tChromeBdH
                    border.width: 1
                    Image {
                        anchors.fill: parent
                        anchors.margins: 3
                        source: "file:///" + res.replace(/\\/g, "/") + "/appicon/app_icon_1024.png"
                        fillMode: Image.PreserveAspectFit
                        sourceSize: Qt.size(60, 60)
                    }
                }
                Column {
                    id: titleCol
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 0
                    Text {
                        text: tr("天气")
                        font.pixelSize: 16
                        font.weight: Font.DemiBold
                        color: root.tMain
                    }
                    Text {
                        text: tr("多源天气分析")
                        font.pixelSize: 10
                        color: root.tSub2
                    }
                }

                // 天气背景预览入口（标题右侧小太阳）：真实液态玻璃小按钮
                Item {
                    width: 30
                    height: 30

                    LiquidGlassButton {
                        objectName: "previewBtn"
                        anchors.centerIn: parent
                        width: 28
                        height: 28
                        iconSize: 15
                        iconSource: "file:///" + res.replace(/\\/g, "/") + "/icons/svg/" + root.theme + "/clear.svg"
                        tooltip: tr("天气背景预览")
                        theme: root.theme
                        active: skyPreview.opened
                        onClicked: skyPreview.opened = !skyPreview.opened
                    }
                }

                // 设置入口（预览图标右侧）
                Item {
                    width: 30
                    height: 30

                    LiquidGlassButton {
                        objectName: "settingsBtn"
                        anchors.centerIn: parent
                        width: 28
                        height: 28
                        iconSize: 15
                        iconSource: "file:///" + res.replace(/\\/g, "/") + "/icons/svg/" + root.theme + "/settings.svg"
                        tooltip: tr("设置")
                        theme: root.theme
                        active: settingsPanel._open
                        onClicked: settingsPanel.open()
                    }
                }
            }

            // ===== 玻璃位置编辑入口（搜索框左侧） =====
            Item {
                id: glassEditEntry
                anchors.right: searchBox.left
                anchors.rightMargin: 8
                anchors.verticalCenter: parent.verticalCenter
                width: 52
                height: 34

                LiquidGlassButton {
                    objectName: "glassEditBtn"
                    anchors.fill: parent
                    label: root.glassEdit ? tr("完成") : tr("编辑")
                    labelSize: 13
                    tooltip: root.glassEdit ? tr("完成编辑并保存") : tr("拖动任意玻璃卡片调整位置")
                    theme: root.theme
                    active: root.glassEdit
                    onClicked: {
                        searchField.focus = false
                        root.glassEdit = !root.glassEdit
                    }
                }
            }

            // 搜索框：左缘跟随标题行实际宽度（英文标题更宽时不会压到“编辑/设置”按钮）
            Rectangle {
                id: searchBox
                anchors.left: titleRow.right
                anchors.leftMargin: 68
                anchors.right: parent.right
                // 右侧有 3 个 36px 按钮 + 108px 窗口控制胶囊（246px）+ 28px 边距，留 316px 防重叠
                anchors.rightMargin: 316
                anchors.verticalCenter: parent.verticalCenter
                height: 38
                radius: 19
                color: loading ? root.tGlassL : root.tGlass
                border.width: 1
                border.color: searchField.activeFocus ? root.tGlassFocus : root.tGlassB
                Behavior on border.color { ColorAnimation { duration: 160 } }

                Image {
                    x: 14
                    anchors.verticalCenter: parent.verticalCenter
                    source: "file:///" + res.replace(/\\/g, "/") + "/icons/svg/" + root.theme + "/search.svg"
                    sourceSize: Qt.size(17, 17)
                    opacity: 0.7
                }

                TextField {
                    id: searchField
                    objectName: "searchField"
                    anchors.fill: parent
                    anchors.leftMargin: 42
                    anchors.rightMargin: 50
                    background: Item {}
                    color: root.tMain
                    placeholderText: tr("搜索城市，如：北京 / 上海 / 广州…")
                    placeholderTextColor: root.tSub4
                    font.pixelSize: 14
                    verticalAlignment: Text.AlignVCenter
                    selectByMouse: true
                    // 输入法组字（preedit，如拼音未上屏）也算实时输入：优先用组字串查询
                    function refreshSuggest() {
                        var pre = ""
                        try { pre = preeditText || "" } catch (e) { pre = "" }
                        var q = (pre.length > 0 ? pre : text).trim()
                        if (q.length >= 1) {
                            var arr = []
                            try { arr = JSON.parse(backend.suggest(q)) } catch (e) {}
                            suggestModel.clear()
                            for (var i = 0; i < arr.length; i++)
                                suggestModel.append(arr[i])
                            suggestPanel.visible =
                                (arr.length > 0 && (activeFocus || root.suggTest))
                        } else {
                            suggestPanel.visible = false
                        }
                    }
                    onTextChanged: {
                        if (regionPicker.opened) regionPicker.opened = false
                        refreshSuggest()
                    }
                    onPreeditTextChanged: refreshSuggest()
                    onActiveFocusChanged: {
                        if (!activeFocus) suggestPanel.visible = false
                        else refreshSuggest()
                    }
                    onAccepted: {
                        suggestPanel.visible = false
                        var q = text.trim()
                        if (!q) {
                            try { q = (preeditText || "").trim() } catch (e) { q = "" }
                        }
                        focus = false
                        if (q) root.manualRequest(q)
                    }
                }

                // 右键菜单（只认右键，左键仍归搜索框）
                MouseArea {
                    anchors.fill: parent
                    acceptedButtons: Qt.RightButton
                    onPressed: function (mouse) {
                        searchField.forceActiveFocus()
                        var p = mapToItem(null, mouse.x, mouse.y)
                        root.showTextMenu(searchField, p.x, p.y)
                    }
                }

                // ===== 地区选择入口（贴在搜索框右端内部，和框体同一圆角，无缝） =====
                Item {
                    id: regionEntry
                    objectName: "regionEntry"
                    width: 44
                    height: parent.height
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter

                    // 分隔线：悬停/展开时淡出，让位给高亮底
                    Rectangle {
                        width: 1
                        height: 18
                        anchors.left: parent.left
                        anchors.verticalCenter: parent.verticalCenter
                        color: root.tDiv
                        opacity: (regionHover.containsMouse || regionPicker.opened) ? 0 : 1
                        Behavior on opacity { NumberAnimation { duration: 140 } }
                    }

                    Rectangle {
                        anchors.fill: parent
                        anchors.margins: 3
                        radius: 16
                        color: regionPicker.opened ? "#332F7CF6"
                               : (regionHover.containsMouse ? root.tGlassH : "transparent")
                        border.width: regionPicker.opened ? 1 : 0
                        border.color: "#803B8DF7"
                        Behavior on color { ColorAnimation { duration: 140 } }
                    }

                    Image {
                        anchors.centerIn: parent
                        source: "file:///" + res.replace(/\\/g, "/") + "/icons/svg/" + root.theme + "/region.svg"
                        sourceSize: Qt.size(17, 17)
                        opacity: regionPicker.opened ? 1.0 : 0.75
                    }

                    MouseArea {
                        id: regionHover
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            var willOpen = !regionPicker.opened
                            regionPicker.opened = willOpen
                            if (willOpen) {
                                searchField.focus = false
                                suggestPanel.visible = false
                            }
                        }
                    }
                }
            }

            // ===== 搜索候选栏（打字实时出词：本地区县/常用城市/国外别名） =====
            Rectangle {
                id: suggestPanel
                visible: false
                z: 80
                anchors.top: searchBox.bottom
                anchors.topMargin: 6
                anchors.left: searchBox.left
                anchors.right: searchBox.right
                height: Math.min(suggestModel.count, 8) * 34 + 2
                radius: 12
                color: "transparent"
                clip: true

                // 磨砂底：把下面的天气背景抓一块做模糊，再压一层 90% 底色，
                // 候选文字和背后的卡片/背景不再互相干扰
                FrostedPanel {
                    anchors.fill: parent
                    cornerRadius: 12
                    tint: root.light ? "#F2F5FAFE" : "#F20B1224"
                    borderColor: root.tGlassB
                }

                ListModel { id: suggestModel }

                ListView {
                    id: suggestList
                    anchors.fill: parent
                    clip: true
                    model: suggestModel
                    interactive: false
                    delegate: Rectangle {
                        width: suggestList.width
                        height: 34
                        radius: 8
                        color: itemHov ? root.tGlassH : "transparent"
                        property bool itemHov: false
                        Text {
                            x: 14
                            anchors.verticalCenter: parent.verticalCenter
                            text: label
                            color: root.tMain
                            font.pixelSize: 13
                        }
                        Text {
                            anchors.right: parent.right
                            anchors.rightMargin: 14
                            anchors.verticalCenter: parent.verticalCenter
                            text: sub
                            color: root.tSub3
                            font.pixelSize: 11
                        }
                        MouseArea {
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onEntered: itemHov = true
                            onExited: itemHov = false
                            onClicked: {
                                searchField.text = label
                                suggestPanel.visible = false
                                root.manualRequest(label)
                            }
                        }
                    }
                }
            }

            // ===== 地区选择面板（搜索框右端按钮）=====
            // 国家 → 省/直辖市 → 市 → 区县；点区县直接搜索，只选到省/市时点「用这个搜索」
            RegionPicker {
                id: regionPicker
                objectName: "regionPicker"
                z: 90
                anchors.top: searchBox.bottom
                anchors.topMargin: 6
                anchors.left: searchBox.left
                width: Math.min(660, searchBox.width)
                height: 404
                theme: root.theme
                lang: {
                    try { return backend.currentLanguage() } catch (e) { return "zh-CN" }
                }
                onPicked: function(label, prov, city, area) {
                    if (!prov) return
                    searchField.text = label
                    searchField.focus = false
                    backend.requestRegion(prov, city, area)
                }
                onClosed: searchField.focus = false
            }

            // 主题 / 设置 / 回到顶部 / 刷新 / 最小化 / 最大化 / 关闭（悬停显示说明气泡）
            Row {
                anchors.right: parent.right
                anchors.rightMargin: 28
                anchors.verticalCenter: parent.verticalCenter
                spacing: 10

                LiquidGlassButton {
                    objectName: "themeBtn"
                    width: 36
                    height: 36
                    iconSize: 20
                    iconSource: "file:///" + res.replace(/\\/g, "/") + "/icons/svg/" +
                                (root.light ? "light/night_clear" : "light/clear") + ".svg"
                    tooltip: tr("切换深浅色主题")
                    theme: root.theme
                    onClicked: {
                        searchField.focus = false
                        root.theme = root.light ? "dark" : "light"
                        backend.saveTheme(root.theme)
                        root.refreshSky()
                    }
                }
                LiquidGlassButton {
                    objectName: "topBtn"
                    width: 36
                    height: 36
                    iconSize: 19
                    iconSource: "file:///" + res.replace(/\\/g, "/") + "/icons/svg/" + root.theme + "/arrow_up.svg"
                    tooltip: tr("回到顶部")
                    theme: root.theme
                    onClicked: root.scrollToTop()
                }
                LiquidGlassButton {
                    id: refreshBtn
                    objectName: "refreshBtn"
                    width: 36
                    height: 36
                    iconSize: 19
                    iconSource: "file:///" + res.replace(/\\/g, "/") + "/icons/svg/" + root.theme + "/refresh.svg"
                    tooltip: root.loading ? tr("正在刷新天气数据…") : tr("刷新天气数据")
                    theme: root.theme
                    active: root.loading
                    busy: root.loading
                    onClicked: {
                        // 手动刷新：从按钮中心扩散一波扫过整屏，边缘跑马灯同时亮起
                        root.triggerRefreshGlow(refreshBtn)
                        root.manualRequest(searchField.text.trim())
                    }

                    // 加载时的呼吸蓝光：内外两层，Sine 往返（1.5s 一吸一呼），
                    // 刷新结束立刻停，不留残影。
                    Rectangle {
                        id: breathe
                        anchors.fill: parent
                        anchors.margins: -5
                        radius: 23
                        color: "transparent"
                        border.width: 1.6
                        border.color: "#9BDCFF"
                        antialiasing: true
                        opacity: 0
                        visible: root.loading
                        SequentialAnimation on opacity {
                            running: root.loading
                            loops: Animation.Infinite
                            NumberAnimation { from: 0.08; to: 0.62; duration: 1500; easing.type: Easing.InOutSine }
                            NumberAnimation { from: 0.62; to: 0.08; duration: 1500; easing.type: Easing.InOutSine }
                        }
                        SequentialAnimation on scale {
                            running: root.loading
                            loops: Animation.Infinite
                            NumberAnimation { from: 0.95; to: 1.10; duration: 1500; easing.type: Easing.InOutSine }
                            NumberAnimation { from: 1.10; to: 0.95; duration: 1500; easing.type: Easing.InOutSine }
                        }
                    }
                    // 外层光晕：更宽更淡，让"呼吸"看起来像发光而不是描边
                    Rectangle {
                        anchors.fill: parent
                        anchors.margins: -10
                        radius: 28
                        color: "transparent"
                        border.width: 3.5
                        border.color: "#42A6FF"
                        antialiasing: true
                        visible: root.loading
                        opacity: breathe.opacity * 0.42
                    }
                }
                // 窗口控制：Apple 液态玻璃三段式胶囊。
                // 胶囊本身是真实折射玻璃；每段悬停时再浮出一枚折射玻璃小丸，按下有涟漪。
                Item {
                    id: winControls
                    width: 108
                    height: 34

                    LiquidGlassSurface {
                        id: winGlass
                        anchors.fill: parent
                        radius: 17
                        theme: root.theme
                        hovered: minBtn.hovered || maxBtn.hovered || closeBtn.hovered
                        hoverLevel: (minBtn.hovered || maxBtn.hovered || closeBtn.hovered) ? 0.55 : 0.0
                        accentAlpha: closeBtn.hovered ? 0.55 : 0.0
                        accentRGB: Qt.vector3d(0.90, 0.28, 0.30)
                    }

                    // 胶囊内缘高光（SDF 描边，和左侧圆按钮同一套，避免 1px 边框像素化）
                    RingBorder {
                        anchors.fill: parent
                        radius: 17
                        lineWidth: 1.3
                        color: root.light ? "#8AFFFFFF" : "#40FFFFFF"
                        strength: 0.95
                    }
                    // 分段细线
                    Rectangle { x: 36; y: 11; width: 1; height: 12; color: root.tDiv }
                    Rectangle { x: 72; y: 11; width: 1; height: 12; color: root.tDiv }

                    Row {
                        anchors.fill: parent

                        WindowControlButton {
                            id: minBtn
                            objectName: "winMinBtn"
                            kind: "min"
                            theme: root.theme
                            onClicked: root.visibility = Window.Minimized
                        }
                        WindowControlButton {
                            id: maxBtn
                            objectName: "winMaxBtn"
                            kind: "max"
                            theme: root.theme
                            maximized: root.maximized
                            onClicked: root.visibility = root.maximized ? Window.Windowed : Window.Maximized
                        }
                        WindowControlButton {
                            id: closeBtn
                            objectName: "winCloseBtn"
                            kind: "close"
                            theme: root.theme
                            onClicked: Qt.quit()
                        }
                    }
                }
            }
        }

        // ================= 主内容（垂直滚动） =================
        Item {
            id: contentArea
            anchors.top: header.bottom
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: sourceBar.top
            // 第二层页面打开时，底层内容不再接收鼠标/滚轮/悬停
            enabled: !root.settingsOpen && !root.previewOpen

            Flickable {
                id: content
                objectName: "contentFlick"
                anchors.fill: parent
                contentWidth: width
                contentHeight: col.implicitHeight
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                // 滚动时立刻同步玻璃卡片的取景位置：靠定时器会慢半拍，
                // 卡片顶边的文字就会被切出半截（顶部栏下面那条"重影"）
                onContentYChanged: root.syncGlassNow()
                flickDeceleration: 3600
                maximumFlickVelocity: 7500
                interactive: !root.glassEdit && !root.settingsOpen && !root.previewOpen
                onMovementStarted: searchField.focus = false
                onFlickStarted: searchField.focus = false

                // 编辑模式彻底锁住页面：触摸板/滚轮也不能上下滚动
                WheelHandler {
                    enabled: root.glassEdit
                    onWheel: function (wheel) { wheel.accepted = true }
                }

                Column {
                    id: col
                    x: 28
                    width: content.width - 56
                    spacing: 16

                    // ============ 当前天气 ============
                    GlassCard {
                        theme: root.theme
                        hoverable: false  // 大卡不浮动，但仍参与鼠标跟随
                        id: currentCard
                        width: parent.width
                        height: Math.max(260, 44 + heroRow.height + 28 + 1 + 24 + 6)
                        pad: 22

                        Column {
                            anchors.fill: parent
                            spacing: 14

                            Item {
                                id: heroRow
                                width: parent.width
                                // 左侧（图标 118 + 城市行 + 76px 温度 + 描述行）实际比 118 高，
                                // 写死 118 会让它垂直居中后上下各溢出十几个像素，
                                // 下沿正好压到下面那条分隔线上 → 线穿字
                                height: Math.max(118, heroLeft.height, aiInline.implicitHeight)

                                Row {
                                    id: heroLeft
                                    anchors.left: parent.left
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 26

                                    WeatherIcon {
                                        key: wd.current ? wd.current.icon : "cloudy"
                                        size: 118
                                        anchors.verticalCenter: parent.verticalCenter
                                    }

                                    Column {
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: 4
                                        Row {
                                            spacing: 8
                                            Text {
                                                // 地名跟着界面语言走：切英文/繁体时用拼音/繁体写
                                                text: wd.location ? root.placeName(wd.location.name) : "--"
                                                font.pixelSize: 22
                                                font.weight: Font.DemiBold
                                                color: root.tMain
                                            }
                                            Text {
                                                text: (wd.location && (wd.location.admin || wd.location.country)) ?
                                                      root.placeName(wd.location.admin + " · " + wd.location.country) : ""
                                                font.pixelSize: 13
                                                color: root.tSub1
                                                // Row 没有 baseline，用等高的行框 + 底部对齐代替，
                                                // 否则这两个字会被锚到卡片外面（顶部栏下面那条半截字）
                                                height: 30
                                                verticalAlignment: Text.AlignBottom
                                            }
                                            Text {
                                                id: locSourceTag
                                                text: {
                                                    var s = wd.location ? (wd.location.loc_source || "") : "";
                                                    if (s === "windows") {
                                                        var acc = wd.location ? wd.location.accuracy_m : 0;
                                                        return acc ? tr("系统定位 ±{acc} 米").replace("{acc}", Math.round(acc)) : tr("系统定位");
                                                    }
                                                    if (s === "remembered") return tr("上次选择");
                                                    if (s === "config") return tr("默认城市");
                                                    if (s === "ip") return tr("IP 定位");
                                                    if (s === "fallback") return tr("默认城市");
                                                    return "";
                                                }
                                                visible: text !== ""
                                                font.pixelSize: 11
                                                color: root.tSub1
                                                height: 30
                                                verticalAlignment: Text.AlignBottom
                                            }
                                        }
                                        Text {
                                            text: root.tempText(wd.current ? wd.current.temp : null)
                                            font.pixelSize: 76
                                            font.weight: Font.Light
                                            color: root.tMain
                                        }
                                        Row {
                                            spacing: 12
                                            Text {
                                                text: wd.current ? tr("{desc} · 体感 {t}").replace("{desc}", wd.current.desc).replace("{t}", root.tempText(wd.current.feels)) : "--"
                                                font.pixelSize: 15
                                                color: root.tSub3
                                            }
                                            Text {
                                                text: (wd.today && wd.today.tmax !== null && wd.today.tmin !== null) ?
                                                      tr("高 {hi}°  低 {lo}°").replace("{hi}", root.fmtT(wd.today.tmax)).replace("{lo}", root.fmtT(wd.today.tmin)) : ""
                                                font.pixelSize: 14
                                                color: root.tSub1
                                            }
                                        }
                                    }
                                }

                                // AI 建议并入当前天气卡：右侧一小块，共用同一块玻璃。
                                // 只有一条细分隔线，不再单独起卡、不再多一层玻璃。
                                Rectangle {
                                    id: aiSep
                                    width: 1
                                    height: Math.min(heroRow.height - 16, 104)
                                    anchors.left: aiInline.left
                                    anchors.leftMargin: -24
                                    anchors.verticalCenter: parent.verticalCenter
                                    color: root.tDiv
                                    visible: aiInline.visible
                                }

                                Item {
                                    id: aiInline
                                    objectName: "aiInline"
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: Math.max(320, Math.min(600, heroRow.width - heroLeft.width - 72))
                                    implicitHeight: aiCol.implicitHeight

                                    Column {
                                        id: aiCol
                                        width: parent.width
                                        spacing: 5

                                        Item {
                                            width: parent.width
                                            height: 26

                                            Row {
                                                anchors.left: parent.left
                                                anchors.verticalCenter: parent.verticalCenter
                                                spacing: 7

                                                Image {
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    source: "file:///" + res.replace(/\\/g, "/") + "/icons/svg/" + root.theme + "/ai.svg"
                                                    sourceSize: Qt.size(16, 16)
                                                }
                                                Text {
                                                    id: aiTitle
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    text: tr("AI 天气建议")
                                                    font.pixelSize: 13
                                                    font.weight: Font.DemiBold
                                                    color: root.tMain
                                                }
                                                Text {
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    width: Math.max(0, aiInline.width - 16 - 7 - aiTitle.implicitWidth - 7 - aiBtnRow.width - 14)
                                                    visible: width > 44
                                                    text: root.aiBusy ? tr("生成中…")
                                                                      : (root.aiReady ? tr("基于本机天气数据 · 不联网搜索") : tr("尚未配置"))
                                                    font.pixelSize: 9
                                                    color: root.tSub4
                                                    elide: Text.ElideRight
                                                }
                                            }

                                            Row {
                                                id: aiBtnRow
                                                anchors.right: parent.right
                                                anchors.verticalCenter: parent.verticalCenter
                                                spacing: 6

                                                LiquidGlassButton {
                                                    objectName: "aiGenerateBtn"
                                                    visible: root.aiReady
                                                    width: Math.max(104, implicitWidth)
                                                    height: 26
                                                    iconSize: 12
                                                    labelSize: 11
                                                    iconSource: "file:///" + res.replace(/\\/g, "/") + "/icons/svg/" + root.theme + "/ai.svg"
                                                    label: root.aiBusy ? tr("生成中…") : (root.aiAdvice !== "" ? tr("重新生成") : tr("生成建议"))
                                                    theme: root.theme
                                                    busy: root.aiBusy
                                                    enabled: !root.aiBusy && root.hasData
                                                    tooltip: tr("用当前天气数据生成 3 条生活建议")
                                                    onClicked: backend.requestAiAdvice()
                                                }
                                                LiquidGlassButton {
                                                    objectName: "aiSetupBtn"
                                                    visible: !root.aiReady
                                                    width: Math.max(92, implicitWidth)
                                                    height: 26
                                                    labelSize: 11
                                                    label: tr("设置 AI")
                                                    theme: root.theme
                                                    tooltip: tr("填写接口地址、端口、模型和 API Key")
                                                    onClicked: {
                                                        settingsPanel.open()
                                                        settingsPanel.goPage("ai")
                                                    }
                                                }
                                            }
                                        }

                                        Text {
                                            width: parent.width
                                            visible: root.aiError !== ""
                                            text: root.aiError
                                            wrapMode: Text.WordWrap
                                            maximumLineCount: 3
                                            elide: Text.ElideRight
                                            lineHeight: 1.35
                                            font.pixelSize: 11
                                            color: "#F87171"
                                        }

                                        Text {
                                            id: aiAdviceText
                                            width: parent.width
                                            visible: root.aiAdvice !== "" && root.aiError === ""
                                            text: root.aiAdvice
                                            wrapMode: Text.WordWrap
                                            maximumLineCount: 5
                                            elide: Text.ElideRight
                                            lineHeight: 1.4
                                            font.pixelSize: 12
                                            color: root.tMain
                                        }

                                        Text {
                                            width: parent.width
                                            visible: root.aiAdvice === "" && root.aiError === "" && !root.aiBusy
                                            text: root.aiReady
                                                  ? tr("用当前天气数据生成 3 条生活建议")
                                                  : tr("填写接口地址、端口、模型和 API Key")
                                            wrapMode: Text.WordWrap
                                            maximumLineCount: 3
                                            elide: Text.ElideRight
                                            lineHeight: 1.4
                                            font.pixelSize: 11
                                            color: root.tSub3
                                        }

                                        Text {
                                            width: parent.width
                                            visible: root.aiBusy && root.aiAdvice === "" && root.aiError === ""
                                            text: tr("正在结合当前天气生成…")
                                            font.pixelSize: 11
                                            color: root.tSub3
                                        }

                                        Text {
                                            width: parent.width
                                            visible: root.aiAdvice !== "" && root.aiError === ""
                                            text: tr("由 AI 生成，仅供参考") + (root.aiModelName !== "" ? " · " + root.aiModelName : "")
                                            font.pixelSize: 9
                                            color: root.tSub4
                                            elide: Text.ElideRight
                                        }
                                    }
                                }
                            }

                            Rectangle {
                                width: parent.width
                                height: 1
                                color: root.tDiv
                            }

                            Row {
                                width: parent.width
                                spacing: 10
                                Text {
                                    text: tr("多源综合温度")
                                    font.pixelSize: 12
                                    color: root.tSub1
                                    anchors.verticalCenter: parent.verticalCenter
                                }

                                Repeater {
                                    model: wd.current ? wd.current.sources : []
                                    delegate: Rectangle {
                                        property var it: modelData
                                        width: chipRow.implicitWidth + 20
                                        height: 24
                                        radius: 12
                                        color: root.chipBg
                                        border.color: root.tChromeBd
                                        border.width: 1
                                        Row {
                                            id: chipRow
                                            anchors.centerIn: parent
                                            spacing: 5
                                            Rectangle {
                                                width: 7
                                                height: 7
                                                radius: 3.5
                                                color: root.srcColor(it.key)
                                                anchors.verticalCenter: parent.verticalCenter
                                            }
                                            Text {
                                                text: root.srcLabel(it.key) + " " + root.fmtT(it.temp) + "°"
                                                font.pixelSize: 12
                                                color: root.tMain
                                                anchors.verticalCenter: parent.verticalCenter
                                            }
                                        }
                                    }
                                }

                                Text {
                                    text: wd.meta && wd.meta.note ? (tr("注意：") + wd.meta.note) : ""
                                    font.pixelSize: 12
                                    color: root.tNote
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: Math.max(0, parent.width - x)
                                    elide: Text.ElideRight
                                }
                            }
                        }
                    }

                    // ============ 天气预警横幅（有预警时才显示） ============
                    Rectangle {
                        id: alarmBanner
                        width: parent.width
                        height: alarmBanner.visible ? implicitHeight : 0
                        implicitHeight: 56
                        radius: 16
                        property string lv: wd.current && wd.current.alarm ? wd.current.alarm.max_level : ""
                        // 颜色判断用后端给的稳定 code（red/orange/yellow/blue），避免翻译后字符串比对失效
                        property string lvCode: wd.current && wd.current.alarm
                                                 ? (wd.current.alarm.max_level_code || "") : ""
                        property color lvColor: {
                            if (lvCode === "red") return "#FF3B30";
                            if (lvCode === "orange") return "#FF9F0A";
                            if (lvCode === "yellow") return "#F5C542";
                            if (lvCode === "blue") return "#4A90D9";
                            return "transparent";
                        }
                        property color lvBg: {
                            if (lvCode === "red") return Qt.rgba(1.0, 0.23, 0.19, 0.30);
                            if (lvCode === "orange") return Qt.rgba(1.0, 0.62, 0.04, 0.28);
                            if (lvCode === "yellow") return Qt.rgba(0.96, 0.77, 0.26, 0.26);
                            if (lvCode === "blue") return Qt.rgba(0.29, 0.56, 0.85, 0.26);
                            return "transparent";
                        }
                        color: lvBg
                        border.width: 1
                        border.color: lvColor
                        Behavior on height { NumberAnimation { duration: 300; easing.type: Easing.InOutQuad } }
                        visible: !!(wd.current && wd.current.alarm && wd.current.alarm.count > 0)

                        Row {
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.leftMargin: 16
                            anchors.rightMargin: 16
                            spacing: 12

                            Rectangle {
                                width: 32
                                height: 32
                                radius: 16
                                color: alarmBanner.lvColor
                                anchors.verticalCenter: parent.verticalCenter
                                Text {
                                    anchors.centerIn: parent
                                    text: "!"
                                    font.pixelSize: 20
                                    font.weight: Font.Bold
                                    color: alarmBanner.lvCode === "red" ? "#FFFFFF" : "#000000"
                                }
                            }

                            Column {
                                spacing: 2
                                Text {
                                    text: {
                                        var a = wd.current && wd.current.alarm ? wd.current.alarm : null;
                                        if (!a) return "";
                                        return tr("{lv}预警 · {type}（共 {n} 条）")
                                                .replace("{lv}", a.max_level)
                                                .replace("{type}", a.max_type)
                                                .replace("{n}", a.count);
                                    }
                                    font.pixelSize: 14
                                    font.weight: Font.DemiBold
                                    color: root.tMain
                                }
                                Text {
                                    text: {
                                        var a = wd.current && wd.current.alarm ? wd.current.alarm : null;
                                        if (!a || !a.items || a.items.length === 0) return "";
                                        var t = a.items[0].title;
                                        return t.length > 36 ? t.substring(0, 36) + "…" : t;
                                    }
                                    font.pixelSize: 11
                                    color: root.tSub3
                                    elide: Text.ElideRight
                                }
                            }
                        }
                    }

                    // ============ 指标磁贴（点中就地放大成 48 小时横卡） ============
                    Item {
                        id: metricHost
                        objectName: "metricHost"
                        width: parent.width
                        // 高度固定为磁贴区总高：展开卡铺满整块指标区，下方卡片不位移
                        height: metricFlow.height
                        clip: true

                        onWidthChanged: {
                            if (expandCard && expandCard.open && !expandCard.seedMode)
                                expandCard.gw = width
                        }

                        Flow {
                            id: metricFlow
                            objectName: "metricFlow"
                            width: parent.width
                            spacing: 12
                            // 展开时底层磁贴保持不动（被不透明展开卡盖住），不淡出到亮背景，避免“其他块变亮”
                            opacity: 1
                            enabled: root.expandKey === ""

                            MetricTile {
                                id: tileThermo
                                objectName: "tileThermo"
                                theme: root.theme
                                width: (metricFlow.width - 36) / 4
                                layoutKey: "m_thermo"
                                iconKey: "thermo"
                                label: tr("体感温度")
                                value: (wd.current && wd.current.feels !== null) ? root.tempText(wd.current.feels) : "--"
                                active: root.expandKey === "m_thermo"
                                onClicked: root.expandMetric("m_thermo", tr("体感温度"), "°" + root.tempUnit,
                                                             (wd.current && wd.current.feels !== null) ? root.fmtT(wd.current.feels) : "--",
                                                             "", "thermo", tileThermo)
                            }
                            MetricTile {
                                id: tileHumidity
                                objectName: "tileHumidity"
                                theme: root.theme
                                width: (metricFlow.width - 36) / 4
                                layoutKey: "m_humidity"
                                iconKey: "humidity"
                                label: tr("湿度")
                                value: (wd.current && wd.current.humidity !== null) ? wd.current.humidity + "%" : "--"
                                active: root.expandKey === "m_humidity"
                                onClicked: root.expandMetric("m_humidity", tr("湿度"), "%",
                                                             (wd.current && wd.current.humidity !== null) ? wd.current.humidity : "--",
                                                             "", "humidity", tileHumidity)
                            }
                            MetricTile {
                                id: tilePressure
                                objectName: "tilePressure"
                                theme: root.theme
                                width: (metricFlow.width - 36) / 4
                                layoutKey: "m_pressure"
                                iconKey: "pressure"
                                label: tr("气压")
                                value: (wd.current && wd.current.pressure !== null) ? wd.current.pressure : "--"
                                sub: "hPa"
                                active: root.expandKey === "m_pressure"
                                onClicked: root.expandMetric("m_pressure", tr("气压"), "hPa",
                                                             (wd.current && wd.current.pressure !== null) ? wd.current.pressure : "--",
                                                             "", "pressure", tilePressure)
                            }
                            MetricTile {
                                id: tileVisibility
                                objectName: "tileVisibility"
                                theme: root.theme
                                width: (metricFlow.width - 36) / 4
                                layoutKey: "m_visibility"
                                iconKey: "visibility"
                                label: tr("能见度")
                                value: (wd.current && wd.current.visibility_km !== null) ? wd.current.visibility_km : "--"
                                sub: "km"
                                active: root.expandKey === "m_visibility"
                                onClicked: root.expandMetric("m_visibility", tr("能见度"), "km",
                                                             (wd.current && wd.current.visibility_km !== null) ? wd.current.visibility_km : "--",
                                                             "", "visibility", tileVisibility)
                            }
                            MetricTile {
                                id: tileWind
                                objectName: "tileWind"
                                theme: root.theme
                                width: (metricFlow.width - 36) / 4
                                layoutKey: "m_winddir"
                                iconKey: "winddir"
                                label: tr("风向 / 风力")
                                value: (wd.current && wd.current.wind_kmh !== null) ? wd.current.wind_kmh + "km/h" : "--"
                                sub: wd.current ? wd.current.wind_dir : ""
                                active: root.expandKey === "m_winddir"
                                onClicked: root.expandMetric("m_winddir", tr("风速"), "km/h",
                                                             (wd.current && wd.current.wind_kmh !== null) ? wd.current.wind_kmh : "--",
                                                             wd.current ? wd.current.wind_dir : "", "winddir", tileWind)
                            }
                            MetricTile {
                                id: tileGust
                                objectName: "tileGust"
                                theme: root.theme
                                width: (metricFlow.width - 36) / 4
                                layoutKey: "m_gust"
                                iconKey: "gust"
                                label: tr("阵风")
                                value: (wd.current && wd.current.wind_gust !== null) ? wd.current.wind_gust : "--"
                                sub: "km/h"
                                active: root.expandKey === "m_gust"
                                onClicked: root.expandMetric("m_gust", tr("阵风"), "km/h",
                                                             (wd.current && wd.current.wind_gust !== null) ? wd.current.wind_gust : "--",
                                                             "", "gust", tileGust)
                            }
                            MetricTile {
                                id: tileUv
                                objectName: "tileUv"
                                theme: root.theme
                                width: (metricFlow.width - 36) / 4
                                layoutKey: "m_uv"
                                iconKey: "uv"
                                label: tr("紫外线")
                                value: (wd.current && wd.current.uv !== null) ? wd.current.uv : "--"
                                sub: (wd.current && wd.current.uv_info) ? wd.current.uv_info.label : ""
                                valueColor: (wd.current && wd.current.uv_info) ? wd.current.uv_info.color : "#FFFFFF"
                                active: root.expandKey === "m_uv"
                                onClicked: root.expandMetric("m_uv", tr("紫外线指数"), "",
                                                             (wd.current && wd.current.uv !== null) ? wd.current.uv : "--",
                                                             (wd.current && wd.current.uv_info) ? wd.current.uv_info.label : "",
                                                             "uv", tileUv)
                            }
                            MetricTile {
                                id: tilePrecip
                                objectName: "tilePrecip"
                                theme: root.theme
                                width: (metricFlow.width - 36) / 4
                                layoutKey: "m_precip"
                                iconKey: "precip"
                                label: tr("当前降水")
                                value: (wd.current && wd.current.precip_mm !== null) ? wd.current.precip_mm : "--"
                                sub: "mm"
                                active: root.expandKey === "m_precip"
                                onClicked: root.expandMetric("m_precip", tr("降水量"), "mm",
                                                             (wd.current && wd.current.precip_mm !== null) ? wd.current.precip_mm : "--",
                                                             "", "precip", tilePrecip)
                            }
                            // 月相磁贴（Apple 天气风格，独立组件）
                            MoonPhaseCard {
                                id: moonCard
                                objectName: "moonCard"
                                theme: root.theme
                                wd: root.wd
                                width: parent.width
                                active: root.expandKey === "m_moon"
                                onClicked: root.expandMetric("m_moon", tr("月相 · 月亮高度角"), "",
                                                             moonCard.info.name,
                                                             tr("照射 ") + moonCard.info.illum + "% · " + tr("月出 ") + moonCard.info.rise,
                                                             "moon", moonCard)
                            }
                        }

                        // 被点磁贴原地放大成整行横卡，只给未来 48 小时
                        MetricExpand {
                            id: expandCard
                            objectName: "metricExpand"
                            theme: root.theme
                            open: false
                            title: root.expandTitle
                            unit: root.expandUnit
                            value: root.expandValue
                            sub: root.expandSub
                            iconKey: root.expandIcon
                            mode: root.expandKey === "m_moon" ? "moon" : "metric"
                            series: root.buildSeries(root.expandKey)
                            onCloseRequested: root.closeExpand()
                            onClosed: {
                                root.expandKey = ""
                                root.expandClosing = false
                            }
                        }
                    }
                    // ============ 空气质量 ============
                    GlassCard {
                        theme: root.theme
                        hoverable: false  // 大卡不浮动，但仍参与鼠标跟随
                        width: parent.width
                        height: 140
                        pad: 18

                        Row {
                            width: parent.width
                            spacing: 22

                            Column {
                                width: 170
                                spacing: 2
                                Text {
                                    text: tr("空气污染")
                                    font.pixelSize: 14
                                    font.weight: Font.DemiBold
                                    color: root.tMain
                                }
                                Row {
                                    spacing: 8
                                    Text {
                                        text: (wd.current && wd.current.aqi !== null) ? wd.current.aqi : "--"
                                        font.pixelSize: 40
                                        font.weight: Font.DemiBold
                                        color: (wd.current && wd.current.aqi_info) ? wd.current.aqi_info.color : "#FFFFFF"
                                    }
                                    Text {
                                        text: (wd.current && wd.current.aqi_info) ? wd.current.aqi_info.label : tr("暂无数据")
                                        font.pixelSize: 14
                                        color: (wd.current && wd.current.aqi_info) ? wd.current.aqi_info.color : "#FFFFFF"
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                }

                                // AQI 0-500 分级刻度条（六档颜色渐变 + 当前值指示点）
                                Item {
                                    width: 170
                                    height: 12
                                    Rectangle {
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.verticalCenter: parent.verticalCenter
                                        height: 5
                                        radius: 2.5
                                        gradient: Gradient {
                                            GradientStop { position: 0.00; color: "#3ED477" }
                                            GradientStop { position: 0.20; color: "#FFD60A" }
                                            GradientStop { position: 0.30; color: "#FF9F0A" }
                                            GradientStop { position: 0.40; color: "#FF3B30" }
                                            GradientStop { position: 0.60; color: "#BF5AF2" }
                                            GradientStop { position: 1.00; color: "#9B2C2C" }
                                        }
                                    }
                                    Rectangle {
                                        width: 8
                                        height: 8
                                        radius: 4
                                        border.width: 1.5
                                        border.color: root.tMain
                                        color: (wd.current && wd.current.aqi_info) ? wd.current.aqi_info.color : "#888888"
                                        x: (wd.current && wd.current.aqi !== null)
                                           ? Math.max(0, Math.min(170 - 8, (wd.current.aqi / 500) * 170))
                                           : 0
                                        y: (parent.height - 8) / 2
                                        visible: !!(wd.current && wd.current.aqi !== null)
                                    }
                                }
                            }

                            MetricTile {
                                theme: root.theme
                                width: 240
                                iconKey: "info"
                                label: tr("PM2.5 细颗粒物（模型）")
                                value: (wd.current && wd.current.pm25 !== null && wd.current.pm25 !== undefined) ? wd.current.pm25 : "--"
                                sub: "µg/m³"
                            }
                            MetricTile {
                                theme: root.theme
                                width: 240
                                iconKey: "info"
                                label: tr("PM10 可吸入颗粒（模型）")
                                value: (wd.current && wd.current.pm10 !== null && wd.current.pm10 !== undefined) ? wd.current.pm10 : "--"
                                sub: "µg/m³"
                            }

                            Column {
                                width: parent.width - 170 - 240 - 240 - 44
                                spacing: 7
                                anchors.verticalCenter: parent.verticalCenter

                                Text {
                                    width: parent.width
                                    text: (wd.current && wd.current.aqi_source === "chinacom")
                                          ? tr("空气污染指数为中国国标 AQI（中国天气网官方实时监测数据）。\nPM2.5 / PM10 为模型推算值，可能与官方监测偏差较大，判断空气质量请以 AQI 为准。")
                                          : tr("空气污染指数按中国 HJ 633-2012 标准换算（Open-Meteo 模型浓度，小时值参考）。")
                                    font.pixelSize: 12
                                    color: root.tSub1
                                    wrapMode: Text.Wrap
                                    lineHeight: 1.55
                                }

                                // AQI 分级图例：六档色点 + 区间，当前档高亮
                                Text {
                                    width: parent.width
                                    textFormat: Text.RichText
                                    text: root.aqiLegendHtml()
                                    font.pixelSize: 11
                                    color: root.tSub1
                                    wrapMode: Text.Wrap
                                    lineHeight: 1.4
                                }
                            }
                        }
                    }

                    // ============ 逐小时 ============
                    GlassCard {
                        theme: root.theme
                        hoverable: false  // 容器大卡不浮动，内部 HourlyTile 小卡浮动
                        width: parent.width
                        height: 300
                        pad: 18

                        Column {
                            anchors.fill: parent
                            spacing: 12

                            Row {
                                width: parent.width
                                Text {
                                    text: tr("逐小时 · 未来 48 小时")
                                    font.pixelSize: 15
                                    font.weight: Font.DemiBold
                                    color: root.tMain
                                }
                                Text {
                                    text: tr("  （左右滑动查看）")
                                    font.pixelSize: 11
                                    color: root.tSub4
                                    anchors.baseline: parent.baseline
                                }
                            }

                            ListView {
                                id: hourlyList
                                width: parent.width
                                height: 226
                                orientation: ListView.Horizontal
                                spacing: 10
                                clip: true
                                boundsBehavior: Flickable.StopAtBounds
                                flickDeceleration: 2800
                                cacheBuffer: 900
                                model: root.hourlyArr
                                delegate: HourlyTile {
                                    theme: root.theme
                                    item: modelData
                                    useF: root.tempUnit === "F"
                                    width: 214
                                }
                            }
                        }
                    }

                    // ============ 15 天预报（滚到附近才实例化：首屏不再一次创建 15 行 200+ 元素） ============
                    Loader {
                        width: parent.width
                        height: item ? item.height : 890
                        active: content.contentY > 260
                        sourceComponent: dailyCardComp
                    }
                    Component {
                        id: dailyCardComp
                    GlassCard {
                        theme: root.theme
                        hoverable: false  // 大卡不浮动，但仍参与鼠标跟随
                        width: parent.width
                        height: 890
                        pad: 18

                        Column {
                            anchors.fill: parent
                            spacing: 6

                            Row {
                                width: parent.width
                                Text {
                                    text: tr("15 天预报 · 多源加权")
                                    font.pixelSize: 15
                                    font.weight: Font.DemiBold
                                    color: root.tMain
                                }
                                Text {
                                    text: tr("  （高低温为 Open-Meteo / ECMWF / wttr.in / 和风 加权平均）")
                                    font.pixelSize: 11
                                    color: root.tSub4
                                    anchors.baseline: parent.baseline
                                }
                            }

                            Column {
                                width: parent.width
                                Repeater {
                                    model: root.dailyArr ? root.dailyArr.slice(0, 15) : []
                                    delegate: DailyRow {
                                        theme: root.theme
                                        item: modelData
                                        useF: root.tempUnit === "F"
                                        barMin: root.convT(root.dMin)
                                        barMax: root.convT(root.dMax)
                                        width: parent.width
                                    }
                                }
                            }
                        }
                    }
                    }
                }
            }
        }

        // ================= 右侧滚动条 =================
        // 只在内容超出时出现；可拖动、可点轨道跳转，静止时半透明不抢视线
        Item {
            id: pageScrollBar
            // 位置用显式坐标绑定：锚到兄弟 item 的边一旦不可解析，锚点会被静默丢弃、
            // 高度变 0，整条滚动条就"消失"（不报错，极难查）。
            x: contentArea.x + contentArea.width - width - 6
            y: contentArea.y + 2
            height: contentArea.height - 4
            width: 10
            z: 6
            enabled: !root.settingsOpen && !root.previewOpen
            // 内容没超出时不占位（比如窗口拉得很高的场景）
            visible: content.contentHeight > content.height + 2
            // MouseArea 只有 containsMouse，没有 hovered；写错会让绑定整体失效
            opacity: (sbDrag.pressed || sbHover.containsMouse) ? 1.0 : 0.55
            Behavior on opacity { NumberAnimation { duration: 150 } }

            readonly property real ratio: content.contentHeight > 0
                                           ? Math.min(1, content.height / content.contentHeight) : 1
            readonly property real thumbH: Math.max(44, height * ratio)
            readonly property real travel: Math.max(1, height - thumbH)
            readonly property real scrollMax: Math.max(1, content.contentHeight - content.height)
            readonly property real thumbY: Math.max(0, Math.min(travel,
                                            travel * (content.contentY / scrollMax)))

            Rectangle {
                id: sbTrack
                anchors.fill: parent
                radius: 5
                color: root.light ? "#121C2B4A" : "#1AFFFFFF"
                // 注意：这里不要再乘 pageScrollBar.opacity，否则等于淡两次（0.55×0.55=0.30），
                // 滑块会淡到几乎看不见——这是上一版"看起来没渲染"的一部分原因
            }

            Rectangle {
                id: sbThumb
                width: 4
                x: (parent.width - width) / 2
                height: pageScrollBar.thumbH
                y: pageScrollBar.thumbY
                radius: 2
                color: root.light ? "#591C2B4A" : "#73FFFFFF"
                Behavior on opacity { NumberAnimation { duration: 150 } }

                // 悬停/拖动时加亮，给一点“摸得到”的反馈
                Rectangle {
                    anchors.fill: parent
                    radius: parent.radius
                    color: root.light ? "#8C1C2B4A" : "#B3FFFFFF"
                    opacity: (sbHover.containsMouse || sbDrag.pressed) ? 1.0 : 0.0
                    Behavior on opacity { NumberAnimation { duration: 130 } }
                }
            }

            MouseArea {
                id: sbHover
                anchors.fill: parent
                hoverEnabled: true
                acceptedButtons: Qt.NoButton
            }

            MouseArea {
                id: sbDrag
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                property real pressY: 0
                property real pressContent: 0
                onPressed: function (mouse) {
                    pressY = mouse.y
                    pressContent = content.contentY
                    // 点在轨道空白处：直接把滑块中心挪到点击位置
                    if (mouse.y < pageScrollBar.thumbY || mouse.y > pageScrollBar.thumbY + sbThumb.height) {
                        var target = (mouse.y - sbThumb.height / 2) / pageScrollBar.travel
                        content.contentY = Math.max(0, Math.min(pageScrollBar.scrollMax,
                                                                 target * pageScrollBar.scrollMax))
                        pressY = mouse.y
                        pressContent = content.contentY
                    }
                }
                onPositionChanged: function (mouse) {
                    if (!pressed) return
                    var k = pageScrollBar.scrollMax / pageScrollBar.travel
                    content.contentY = Math.max(0, Math.min(pageScrollBar.scrollMax,
                                                             pressContent + (mouse.y - pressY) * k))
                }
            }
        }

        // ================= 数据源底栏 =================
        Rectangle {
            id: sourceBar
            height: 50
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            color: root.tBar
            border.color: root.tDiv
            border.width: 1
            radius: 0

            Row {
                anchors.left: parent.left
                anchors.leftMargin: 28
                anchors.verticalCenter: parent.verticalCenter
                spacing: 6
                Text {
                    text: tr("数据来源：")
                    font.pixelSize: 12
                    color: root.tSub2
                    anchors.verticalCenter: parent.verticalCenter
                }
                Repeater {
                    model: wd.source_links ? wd.source_links : []
                    delegate: Row {
                        opacity: (modelData.enabled === false) ? 0.4 : 1.0
                        spacing: 6
                        Text {
                            text: modelData.name
                            font.pixelSize: 12
                            color: root.light ? "#1E6FD9" : "#7DD3FC"
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: backend.openLink(modelData.url)
                            }
                        }
                        Text {
                            text: index === (wd.source_links.length - 1) ? "" : "·"
                            font.pixelSize: 12
                            color: root.light ? "#661C2B4A" : "#66FFFFFF"
                            anchors.verticalCenter: parent.verticalCenter
                        }
                    }
                }
            }

            Text {
                anchors.right: parent.right
                anchors.rightMargin: 28
                anchors.verticalCenter: parent.verticalCenter
                text: (wd.meta ? tr("更新 ") + wd.meta.updated + "  ·  " : "") +
                      (wd.current ? wd.current.sources.length + tr(" 个数据源综合") : "") +
                      (wd.meta && wd.meta.cache_hit && !root.loading ? tr("  ·  缓存数据") : "") +
                      (root.loading && root.hasData ? tr("  ·  更新中…") : "")
                font.pixelSize: 12
                color: root.tSub2
            }
        }

        // ================= 加载遮罩 =================
        Rectangle {
            id: loadingOverlay
            anchors.fill: parent
            color: root.tOverlay
            // 有缓存/已有数据时不遮全屏：刷新只在右上角转圈，启动即可操作
            visible: root.loading && !root.hasData
            Behavior on visible { enabled: false }

            Column {
                anchors.centerIn: parent
                spacing: 16
                Image {
                    anchors.horizontalCenter: parent.horizontalCenter
                    source: "file:///" + res.replace(/\\/g, "/") + "/icons/svg/" + root.theme + "/loading.svg"
                    sourceSize: Qt.size(52, 52)
                    RotationAnimation on rotation {
                        running: root.loading
                        from: 0
                        to: 360
                        duration: 1100
                        loops: Animation.Infinite
                    }
                }
                Text {
                    text: tr("正在从多源获取天气数据…")
                    font.pixelSize: 14
                    color: root.tSub3
                }
            }
        }

        // ================= Toast =================
        Rectangle {
            id: toast
            visible: toastText.text.length > 0
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.bottom: sourceBar.top
            anchors.bottomMargin: 16
            width: Math.min(520, toastText.implicitWidth + 44)
            height: 40
            radius: 20
            color: "#D9DC3C3C"
            Text {
                id: toastText
                anchors.centerIn: parent
                text: ""
                font.pixelSize: 13
                color: root.tMain
                elide: Text.ElideRight
                width: parent.width - 36
                horizontalAlignment: Text.AlignHCenter
            }
            Timer {
                id: toastTimer
                interval: 6000
                running: toastText.text.length > 0
                onTriggered: toastText.text = ""
            }
        }

        // ================= 玻璃位置编辑工具条 =================
        Rectangle {
            id: glassEditBar
            visible: root.glassEdit
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: header.bottom
            anchors.topMargin: 10
            z: 900
            width: editBarRow.implicitWidth + 28
            height: 44
            radius: 22
            color: root.light ? "#EFF4FA" : "#1B2748"
            border.width: 1
            border.color: root.tChromeBdH

            Row {
                id: editBarRow
                anchors.centerIn: parent
                spacing: 10
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: tr("拖动小卡片互换位置")
                    font.pixelSize: 12
                    color: root.tMain
                }
                Rectangle {
                    property bool hov: false
                    width: 60; height: 28; radius: 14
                    color: hov ? root.tGlassH : root.tGlass
                    border.width: 1; border.color: root.tGlassB
                    Behavior on color { ColorAnimation { duration: 160 } }
                    Text { anchors.centerIn: parent; text: tr("重置"); font.pixelSize: 12; color: root.tMain }
                    MouseArea {
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onEntered: parent.hov = true
                        onExited: parent.hov = false
                        onClicked: root.resetGlassLayout()
                    }
                    TipBubble { text: tr("恢复默认位置"); hovered: parent.hov; theme: root.theme }
                }
                Rectangle {
                    property bool hov: false
                    width: 64; height: 28; radius: 14
                    color: hov ? "#5C3B82F6" : "#3B82F6"
                    border.width: 1; border.color: "#7DD3FC"
                    Behavior on color { ColorAnimation { duration: 160 } }
                    Text { anchors.centerIn: parent; text: tr("完成"); font.pixelSize: 12; color: "#FFFFFF" }
                    MouseArea {
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onEntered: parent.hov = true
                        onExited: parent.hov = false
                        onClicked: {
                            root.glassEdit = false
                            root.showToast(tr("玻璃位置已保存"), "#D910B981", 2400)
                        }
                    }
                    TipBubble { text: tr("完成编辑并保存"); hovered: parent.hov; theme: root.theme }
                }
            }
        }

        // ===== 雨滴动效：雨天雨滴落在玻璃上缓缓滑落（全窗口最顶层，点击穿透） =====
        RainDrops {
            anchors.fill: parent
            z: 1000
            active: root.isRain
            theme: root.theme
        }

        // ===== 天气背景预览面板（入口为标题右侧小太阳，开合带过渡动画） =====
        SkyPreview {
            id: skyPreview
            objectName: "skyPreview"
            z: 1200
            theme: root.theme
            assets: res
            wd: root.wd
            solarElev: root.solarElev
            onOpenedChanged: root.previewOpen = opened
        }

        // ==================== 登录页（chrome 内最顶层） ====================
        Rectangle {
            id: loginPage
            anchors.fill: parent
            visible: false
            z: 99999
            color: "#0F172A"

            // 拦截所有事件，不让底层响应
            MouseArea {
                anchors.fill: parent
            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.top: parent.top
                anchors.topMargin: 200
                text: tr("天气")
                font.pixelSize: 32
                color: "#FFFFFF"
            }
            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.top: parent.top
                anchors.topMargin: 250
                text: tr("登录以同步你的天气偏好")
                font.pixelSize: 14
                color: "#94A3B8"
            }
            Rectangle {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.top: parent.top
                anchors.topMargin: 300
                width: 320; height: 44; radius: 12
                color: "#1E293B"
                Text {
                    anchors.centerIn: parent
                    text: tr("邮箱地址")
                    font.pixelSize: 14
                    color: "#64748B"
                }
            }
            Rectangle {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.top: parent.top
                anchors.topMargin: 360
                width: 320; height: 44; radius: 12
                color: "#1E293B"
                Text {
                    anchors.centerIn: parent
                    text: tr("5 位数字验证码")
                    font.pixelSize: 14
                    color: "#64748B"
                }
            }
            Rectangle {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.top: parent.top
                anchors.topMargin: 420
                width: 320; height: 44; radius: 22
                color: "#3B82F6"
                Text { anchors.centerIn: parent; text: tr("进入天气"); font.pixelSize: 15; color: "#FFFFFF"; font.weight: Font.DemiBold }
                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: loginPage.visible = false
                }
            }
            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.top: parent.top
                anchors.topMargin: 480
                text: tr("跳过登录")
                font.pixelSize: 12
                color: "#64748B"
                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: loginPage.visible = false
                }
            }
        }
    }

    // ================= 窗口缩放手柄（根层最上方，不被圆角裁剪/顶栏/滚动条遮挡） =================
    Item {
        id: resizeLayer
        objectName: "resizeLayer"
        anchors.fill: parent
        z: 5000
        ResizeHandle { objectName: "resizeLeft"; win: root; edges: Qt.LeftEdge }
        ResizeHandle { objectName: "resizeRight"; win: root; edges: Qt.RightEdge }
        ResizeHandle { objectName: "resizeTop"; win: root; edges: Qt.TopEdge }
        ResizeHandle { objectName: "resizeBottom"; win: root; edges: Qt.BottomEdge }
        ResizeHandle { objectName: "resizeTopLeft"; win: root; edges: Qt.LeftEdge | Qt.TopEdge }
        ResizeHandle { objectName: "resizeTopRight"; win: root; edges: Qt.RightEdge | Qt.TopEdge }
        ResizeHandle { objectName: "resizeBottomLeft"; win: root; edges: Qt.LeftEdge | Qt.BottomEdge }
        ResizeHandle { objectName: "resizeBottomRight"; win: root; edges: Qt.RightEdge | Qt.BottomEdge }
    }

    // ================= 太阳高度角与滚动控制 =================
    // 依据经纬度与当前时刻计算真太阳高度角（含均时差修正，误差在分钟量级）
    function solarElevationDeg(lat, lon, dt) {
        var rad = Math.PI / 180
        var jd = dt.getTime() / 86400000 + 2440587.5
        var n = jd - 2451545.0
        var L = (280.460 + 0.9856474 * n) % 360
        if (L < 0) L += 360
        var g = (357.528 + 0.9856003 * n) % 360
        if (g < 0) g += 360
        var lambda = L + 1.915 * Math.sin(g * rad) + 0.020 * Math.sin(2 * g * rad)
        var eps = (23.439 - 0.0000004 * n) * rad
        var dec = Math.asin(Math.sin(eps) * Math.sin(lambda * rad))
        var B = 360 * (n - 81) / 364 * rad
        var eot = 9.87 * Math.sin(2 * B) - 7.53 * Math.cos(B) - 1.5 * Math.sin(B)
        var utcH = dt.getUTCHours() + dt.getUTCMinutes() / 60 + dt.getUTCSeconds() / 3600
        var solarH = utcH + lon / 15 + eot / 60
        var Ha = (solarH - 12) * 15 * rad
        var s = Math.sin(lat * rad) * Math.sin(dec) + Math.cos(lat * rad) * Math.cos(dec) * Math.cos(Ha)
        if (s > 1) s = 1
        if (s < -1) s = -1
        return Math.asin(s) / rad
    }

    // 太阳方位角（正北 0°，顺时针）：用于计算玻璃高光/阴影的方向
    function solarAzimuthDeg(lat, lon, dt) {
        var rad = Math.PI / 180
        var jd = dt.getTime() / 86400000 + 2440587.5
        var n = jd - 2451545.0
        var L = (280.460 + 0.9856474 * n) % 360
        if (L < 0) L += 360
        var g = (357.528 + 0.9856003 * n) % 360
        if (g < 0) g += 360
        var lambda = L + 1.915 * Math.sin(g * rad) + 0.020 * Math.sin(2 * g * rad)
        var eps = (23.439 - 0.0000004 * n) * rad
        var dec = Math.asin(Math.sin(eps) * Math.sin(lambda * rad))
        var B = 360 * (n - 81) / 364 * rad
        var eot = 9.87 * Math.sin(2 * B) - 7.53 * Math.cos(B) - 1.5 * Math.sin(B)
        var utcH = dt.getUTCHours() + dt.getUTCMinutes() / 60 + dt.getUTCSeconds() / 3600
        var solarH = utcH + lon / 15 + eot / 60
        var Ha = (solarH - 12) * 15 * rad
        var y = -Math.sin(Ha)
        var x = Math.tan(dec) * Math.cos(lat * rad) - Math.sin(lat) * Math.cos(Ha)
        var az = Math.atan2(y, x) / rad + 180
        return (az % 360 + 360) % 360
    }

    // 从当前数据包中取经纬度；优先 location（聚合结果里 meta 通常不带坐标），缺失时回退北京
    function updateSolar() {
        var lat = 39.9042
        var lon = 116.4074
        var loc = root.wd && root.wd.location ? root.wd.location : null
        if (loc) {
            var a = parseFloat(loc.lat)
            var b = parseFloat(loc.lon)
            if (!isNaN(a) && !isNaN(b)) { lat = a; lon = b }
        }
        var m = root.wd && root.wd.meta ? root.wd.meta : null
        if (m) {
            var c = parseFloat(m.lat)
            var d = parseFloat(m.lon)
            if (!isNaN(c) && !isNaN(d)) { lat = c; lon = d }
        }
        var now = new Date()
        root.solarElev = root.solarElevationDeg(lat, lon, now)
        // 方位角映射到屏幕空间：北=上、东=右；低太阳角时光线更水平
        var az = root.solarAzimuthDeg(lat, lon, now) * Math.PI / 180
        var horiz = Math.max(0.25, Math.cos(root.solarElev * Math.PI / 180))
        var sx = Math.sin(az) * horiz
        var sy = -Math.cos(az) * horiz
        // 夜间没有太阳，回退到左上冷光；鼠标跟随时会覆盖这个方向
        if (root.solarElev <= 0) {
            sx = -0.6
            sy = -0.8
        }
        var len = Math.sqrt(sx * sx + sy * sy) || 1
        root.sunDir = Qt.vector2d(sx / len, sy / len)
        root.sunLevel = Math.max(0.25, Math.min(1, (root.solarElev + 8) / 45))
    }

    // 回到顶部：从当前位置平滑过渡，不做瞬移
    function scrollToTop() {
        if (content.contentY <= 0) return
        scrollTopAnim.stop()
        scrollTopAnim.from = content.contentY
        scrollTopAnim.to = 0
        scrollTopAnim.start()
    }

    // ================= 数据绑定 =================
    function srcLabel(k) {
        var m = { "open-meteo": "Open-Meteo", "chinacom": tr("中国天气网"), "gfs": "GFS",
                  "ecmwf": "ECMWF", "wttr.in": "wttr.in", "qweather": tr("和风天气") }
        return m[k] || k
    }
    function srcColor(k) {
        var dark = { "open-meteo": "#7DD3FC", "chinacom": "#FB7185", "gfs": "#A78BFA",
                     "ecmwf": "#F472B6", "wttr.in": "#34D399", "qweather": "#FBBF24" }
        var light = { "open-meteo": "#1E6FD9", "chinacom": "#C7446E", "gfs": "#7C5CE0",
                      "ecmwf": "#D2458F", "wttr.in": "#0FA36B", "qweather": "#C07A00" }
        var m = root.light ? light : dark
        return m[k] || (root.light ? "#2E4A7A" : "#CFE7FF")
    }
    // AQI 六档分级图例（RichText）：色点始终显示档位色，当前档加粗着色
    function aqiLegendHtml() {
        var lv = (root.wd && root.wd.current && root.wd.current.aqi_info) ? root.wd.current.aqi_info.label : ""
        var items = [[tr("优"), "≤50", "#3ED477"], [tr("良"), "≤100", "#FFD60A"], [tr("轻度"), "≤150", "#FF9F0A"],
                     [tr("中度"), "≤200", "#FF3B30"], [tr("重度"), "≤300", "#BF5AF2"], [tr("严重"), "&gt;300", "#9B2C2C"]]
        var parts = []
        for (var i = 0; i < items.length; i++) {
            var n = items[i][0], r = items[i][1], c = items[i][2]
            var cur = (lv.indexOf(n) === 0)
            var dot = '<font color="' + c + '">●</font>'
            var txt = cur ? ('<font color="' + c + '"><b>' + n + r + '</b></font>') : (n + r)
            parts.push(dot + " " + txt)
        }
        return parts.join("&nbsp;&nbsp;")
    }

    // 当前天气状况 → 实景背景图（苹果天气风格；图标键集见 assets/icons/svg/dark）
    function skyKey() {
        if (!root.wd || !root.wd.current || !root.wd.current.icon) return "sky_clear.jpg"
        var k = root.wd.current.icon
        // 夜间：晴/局部多云 → 夜空；其余（云/雨/雪/雾/雷）→ 夜间多云实景，避免白天场景
        if (root.wd.current.is_day === false) {
            return (k === "night_clear" || k === "clear" || k === "partly" || k === "night_partly")
                   ? "sky_night.jpg" : "sky_night_cloudy.jpg"
        }
        var map = {
            "clear": "sky_clear.jpg",
            "partly": "sky_partly.jpg", "night_partly": "sky_partly.jpg",
            "cloudy": "sky_cloudy.jpg", "overcast": "sky_cloudy.jpg",
            "rain": "sky_rain.jpg", "heavy_rain": "sky_rain.jpg", "showers": "sky_rain.jpg",
            "heavy_showers": "sky_rain.jpg", "drizzle": "sky_rain.jpg", "freezing": "sky_rain.jpg",
            "snow": "sky_snow.jpg", "heavy_snow": "sky_snow.jpg", "snow_showers": "sky_snow.jpg",
            "heavy_snow_showers": "sky_snow.jpg", "snow_grains": "sky_snow.jpg",
            "fog": "sky_fog.jpg",
            "thunder": "sky_thunder.jpg", "thunder_hail": "sky_thunder.jpg",
            "night_clear": "sky_night.jpg"
        }
        return map[k] || "sky_clear.jpg"
    }
    // 深色主题下刷新背景（数据更新 / 主题切换共用）
    function refreshSky() {
        if (root.light) return
        bgImage.opacity = 0
        bgImage.source = "file:///" + res.replace(/\\/g, "/") + "/ui/sky/" + root.skyKey()
        bgFade.start()
        root.touchGlass()
    }

    Connections {
        target: backend
        function onLoadingChanged(v) { root.loading = v }
        function onAiBusyChanged(v) { root.aiBusy = v }
        function onAiAdviceReady(t) {
            root.aiAdvice = t
            root.aiError = ""
            root.showToast(tr("AI 建议已生成"), "#D910B981", 2400)
        }
        function onAiAdviceError(m) {
            root.aiError = m
            root.showToast(tr("AI 建议生成失败"), "#D9DC3C3C", 3600)
        }
        function onAiTestFinished(ok, msg) {
            settingsPanel.aiTestBusy = false
            settingsPanel.aiTestOk = ok
            settingsPanel.aiTestMsg = msg
        }
        function onFeedbackBusyChanged(v) { root.fbBusy = v }
        function onFeedbackFinished(ok, msg) {
            root.fbBusy = false
            root.fbOk = ok
            root.fbMsg = msg
            if (ok) root.showToast(tr("反馈已发送"), "#D910B981", 3200)
            else root.showToast(tr("反馈发送失败") + "：" + msg, "#D9DC3C3C", 4200)
        }
        function onDataLoaded(d) {
            root.hasData = true
            root.wd = d
            root.refreshAiStatus()
            listFillTimer.restart()
            var asked = root.refreshRequested
            var cacheHit = !!(d.meta && d.meta.cache_hit)
            root.refreshRequested = false
            root.pendingQuery = ""
            if (asked) {
                if (cacheHit)
                    root.showToast(tr("缓存数据 · ") + root.fmtUpdated(d.meta) + tr("（后台正在更新）"), "#D9368BFA", 4200)
                else
                    root.showToast(tr("数据已更新 · ") + root.fmtUpdated(d.meta), "#D910B981", 3200)
            }
            if (d.daily && d.daily.length) {
                var mn = 999, mx = -999
                for (var i = 0; i < d.daily.length; i++) {
                    if (d.daily[i].tmin !== null && d.daily[i].tmin < mn) mn = d.daily[i].tmin
                    if (d.daily[i].tmax !== null && d.daily[i].tmax > mx) mx = d.daily[i].tmax
                }
                if (mn !== 999) root.dMin = mn
                if (mx !== -999) root.dMax = mx
            }
        }
        function onErrorOccurred(m) {
            root.refreshFailed = true
            root.refreshRequested = false
            root.pendingQuery = ""
            root.showToast(tr("获取数据失败：") + m, "#D9DC3C3C", 5000)
        }
    }

    Component.onCompleted: {
        // 玻璃采样：滚动跟随 Flickable 内容层（滚动时只更新坐标，不重抓纹理）
        root.glassFollow = content.contentItem
        glassWarmup.start()   // 首帧渲染后再开玻璃（详见 glassReady 注释）
        // 等首帧渲染完再请求；有缓存时 200ms 内即可上屏，后台再拉新数据
        startupTimer.start()
        root.refreshAiStatus()
        // 桌面小组件：无 owner 顶层窗，不随主窗最小化/收托盘一起隐藏
        if (root.widgetWin === null) {
            root.widgetWin = widgetComp.createObject(null)
            try { backend.widgetAttach(root.widgetWin) } catch (e) {}
        }
        // 托盘右键菜单窗（同样独立创建，主窗隐藏时也能弹）
        if (root.trayMenuWin === null)
            root.trayMenuWin = trayMenuComp.createObject(null)
    }

    // 整窗抓图（含设置/预览等浮层），用于验证第二层界面
    signal grabAllRequested(string path)
    onGrabAllRequested: function (path) {
        var target = root.contentItem || chrome
        target.grabToImage(function (resp) {
            if (resp) {
                if (resp.saveToFile) {
                    resp.saveToFile(path)
                } else if (resp.image) {
                    backend.saveImage(resp.image, path)
                }
            }
        })
    }

    // 供 --screenshot 验证模式调用：离屏抓取整窗图像
    signal grabRequested(string path)
    onGrabRequested: function (path) {
        chrome.grabToImage(function (resp) {
            if (resp) {
                if (resp.saveToFile) {
                    resp.saveToFile(path)
                } else if (resp.image) {
                    backend.saveImage(resp.image, path)
                }
            }
        })
    }

    // 滚到内容底部抓图（验证 15 天预报等下方区域），抓完恢复原位
    signal grabFullRequested(string path)
    onGrabFullRequested: function (path) {
        content.contentY = Math.max(0, col.height - content.height)
        backend.report("y=" + content.contentY + " cH=" + content.contentHeight + " visH=" + content.height)
        chrome.grabToImage(function (resp) {
            if (resp && resp.image) {
                backend.saveImage(resp.image, path)
            }
            content.contentY = 0
        })
    }

    signal grabAtRequested(string path, int y)
    onGrabAtRequested: function (path, y) {
        content.contentY = Math.max(0, Math.min(y, col.height - content.height))
        chrome.grabToImage(function (resp) {
            if (resp && resp.image) {
                backend.saveImage(resp.image, path)
            }
            content.contentY = 0
        })
    }

    // ==================== 设置面板（横向布局 + 草稿值 + 保存配置） ====================
    Rectangle {
        id: settingsPanel
        objectName: "settingsPanel"
        anchors.fill: parent
        visible: false
        opacity: 0
        color: "transparent"
        z: 1300

        property bool _open: false
        property string page: "general"          // general / data / anim / about
        readonly property bool animPage: page === "anim"
        property bool dirty: false
        property bool savedFlash: false

        // 草稿值：点击选项只改这里，点“保存配置”才写入磁盘并应用到主界面。
        // 折射强度是例外：拖动滑块时实时预览，关闭面板未保存则恢复到上次保存值。
        property int refreshMin: 10
        property int alarmMin: 30
        property int timeoutSec: 20
        property string tempUnit: "C"
        property string animLevel: "full"
        property bool bgMotionDraft: true
        property string backupSource: "auto"
        property real hoverBrightness: 1.0
        property real glassRefractionDraft: 20.0
        property real savedRefraction: 20.0
        property string themeDraft: "dark"
        property bool glassFloatDraft: true
        property bool mouseFollowDraft: true
        property string languageDraft: "zh-CN"
        // 桌面小组件 / 关闭行为草稿
        property bool widgetEnabledDraft: false
        property string closeActionDraft: "tray"

        // AI 草稿：API Key 单独存放，保存后立即清空，绝不回填明文
        property bool aiEnabledDraft: true
        property string aiBaseDraft: "https://open.bigmodel.cn/api/paas/v4"
        property int aiPortDraft: 443
        property string aiModelDraft: "glm-4.7-flash"
        property string aiKeyDraft: ""
        property bool aiHasKey: false
        property bool aiClearKey: false
        property bool aiRevealKey: false
        property int aiTimeoutDraft: 60
        property real aiTempDraft: 0.4
        property int aiMaxTokensDraft: 600
        property bool aiTestBusy: false
        property bool aiTestOk: false
        property string aiTestMsg: ""

        readonly property var navItems: [
            { key: "general", label: "通用" },
            { key: "data", label: "数据与更新" },
            { key: "widget", label: "桌面小组件" },
            { key: "anim", label: "动画效果" },
            { key: "ai", label: "设置 AI" },
            { key: "about", label: "关于" }
        ]

        function markDirty() {
            dirty = true
            savedFlash = false
        }

        function goPage(p) {
            page = p
            settingsFlick.contentY = 0
        }

        function open() {
            if (skyPreview.opened) skyPreview.opened = false
            searchField.focus = false
            _open = true
            root.settingsOpen = true
            page = "general"
            dirty = false
            savedFlash = false
            visible = true
            // 读取当前设置（不立即应用到主界面，必须点“保存配置”）
            try {
                var s = JSON.parse(backend.getSettings())
                refreshMin = s.refresh_minutes || 10
                alarmMin = s.alarm_minutes || 30
                timeoutSec = s.timeout_sec || 20
                tempUnit = s.temp_unit || "C"
                animLevel = s.anim_level || "full"
                bgMotionDraft = s.bg_motion !== false
                backupSource = s.backup_source || "auto"
                hoverBrightness = (typeof s.hover_brightness === "number") ? s.hover_brightness : 1.0
                glassRefractionDraft = (typeof s.glass_refraction === "number") ? s.glass_refraction : 20.0
                savedRefraction = glassRefractionDraft
                themeDraft = s.theme || "dark"
                glassFloatDraft = s.glass_float !== false
                mouseFollowDraft = s.mouse_follow !== false
                languageDraft = s.language || "zh-CN"
                widgetEnabledDraft = s.widget_enabled === true
                // 设置页只有两个选项；首次未选择（ask）时默认显示“收到托盘”
                closeActionDraft = (s.close_action === "quit") ? "quit" : "tray"
                aiEnabledDraft = s.ai_enabled !== false
                aiBaseDraft = s.ai_base_url || "https://open.bigmodel.cn/api/paas/v4"
                aiPortDraft = s.ai_port || 443
                aiModelDraft = s.ai_model || "glm-4.7-flash"
                aiTimeoutDraft = s.ai_timeout_sec || 60
                aiTempDraft = (typeof s.ai_temperature === "number") ? s.ai_temperature : 0.4
                aiMaxTokensDraft = s.ai_max_tokens || 600
                aiHasKey = !!s.ai_has_key
                aiKeyDraft = ""
                aiClearKey = false
                aiRevealKey = false
                aiTestBusy = false
                aiTestOk = false
                aiTestMsg = ""
            } catch (e) {
                themeDraft = root.theme
                savedRefraction = root.glassRefraction
                glassRefractionDraft = root.glassRefraction
            }
            // 打开面板时让实际折射与已保存值一致（上次预览未保存时会被恢复）
            root.glassRefraction = glassRefractionDraft
            // 反馈通道是否已启用（只问布尔，不回传 key）
            root.fbReady = backend.feedbackReady()
            root.fbMsg = ""
            root.fbOk = false
            root.fbBusy = false
            settingsFlick.contentY = 0
            // Slider 被拖动后会断开 value 绑定，这里显式同步，避免二次打开显示旧值
            brightnessSlider.value = hoverBrightness
            refractionSlider.value = glassRefractionDraft
            // AI 输入框同理：打开时用已保存配置回填（密钥永远留空）
            aiBaseField.text = aiBaseDraft
            aiPortField.text = String(aiPortDraft)
            aiModelField.text = aiModelDraft
            aiTimeoutField.text = String(aiTimeoutDraft)
            aiTempField.text = String(aiTempDraft)
            aiMaxTokensField.text = String(aiMaxTokensDraft)
            aiKeyField.text = ""
            fadeIn.start()
        }

        function close() {
            _open = false
            root.settingsOpen = false
            // 折射为实时预览：未保存就关闭时恢复上次保存值
            root.glassRefraction = savedRefraction
            // 不把刚输入的 Key 留在界面内存里
            aiKeyDraft = ""
            aiRevealKey = false
            aiClearKey = false
            aiTestBusy = false
            aiTestMsg = ""
            fadeOut.start()
        }

        function save() {
            var payload = {
                refresh_minutes: refreshMin,
                alarm_minutes: alarmMin,
                timeout_sec: timeoutSec,
                temp_unit: tempUnit,
                anim_level: animLevel,
                bg_motion: bgMotionDraft,
                backup_source: backupSource,
                hover_brightness: hoverBrightness,
                glass_refraction: glassRefractionDraft,
                theme: themeDraft,
                glass_float: glassFloatDraft,
                mouse_follow: mouseFollowDraft,
                language: languageDraft,
                ai_enabled: aiEnabledDraft,
                ai_base_url: aiBaseDraft,
                ai_port: aiPortDraft,
                ai_model: aiModelDraft,
                ai_api_key: aiKeyDraft,
                ai_clear_key: aiClearKey,
                ai_timeout_sec: aiTimeoutDraft,
                ai_temperature: aiTempDraft,
                ai_max_tokens: aiMaxTokensDraft
            }
            var ok = false
            try { ok = backend.saveSettings(JSON.stringify(payload)) } catch (e) { ok = false }
            if (!ok) {
                root.showToast(tr("保存失败，请重试"), "#D9DC3C3C", 3200)
                return
            }
            // 保存成功后才把草稿应用到主界面
            root.tempUnit = tempUnit
            root.animLevel = animLevel
            root.bgMotion = bgMotionDraft
            root.hoverBrightness = hoverBrightness
            root.glassRefraction = glassRefractionDraft
            savedRefraction = glassRefractionDraft
            root.glassFloat = glassFloatDraft
            root.mouseFollow = mouseFollowDraft
            root.theme = themeDraft
            if (themeDraft === "dark") root.refreshSky()
            // 小组件开关与关闭行为：独立存盘，立即生效
            try {
                backend.setWidgetEnabled(widgetEnabledDraft)
                root.widgetEnabled = widgetEnabledDraft
                backend.setCloseAction(closeActionDraft)
                root.closeAction = closeActionDraft
            } catch (e) {}
            // 密钥只在保存瞬间交给后端：成功即清空草稿，界面永远不保留明文
            if (aiKeyDraft.trim() !== "") aiHasKey = true
            if (aiClearKey) aiHasKey = false
            aiKeyDraft = ""
            aiClearKey = false
            aiRevealKey = false
            aiTestMsg = ""
            root.refreshAiStatus()
            dirty = false
            savedFlash = true
            savedTimer.restart()
            root.showToast(tr("保存成功"), "#D910B981", 2600)
            // 语言变更：界面文案需要整体重建，交给 Python 端延迟执行
            try {
                if (languageDraft !== backend.currentLanguage()) backend.applyLanguage(languageDraft)
            } catch (e) {}
        }

        // 半透明背景遮罩：点击关闭；滚轮与点击都不穿透
        Rectangle {
            anchors.fill: parent
            color: root.tOverlay
            MouseArea {
                anchors.fill: parent
                preventStealing: true
                onClicked: settingsPanel.close()
                onWheel: function (wheel) { wheel.accepted = true }
            }
        }

        // 设置面板本体：横向桌面布局，左导航 + 右内容；面板本身即为真实液态玻璃
        GlassCard {
            id: settingsBox
            objectName: "settingsBox"
            anchors.centerIn: parent
            width: Math.min(920, root.width - 100)
            height: Math.min(640, root.height - 80)
            radius: 24
            pad: 0
            theme: root.theme
            hoverable: false
            applyOffsetTransform: false
            // 面板比普通卡片略厚一点：保留折射/高光，同时保证文字可读
            tintAlpha: root.light ? 0.26 : 0.52
            transform: Scale {
                id: panelScale
                xScale: 0.96
                yScale: 0.96
                origin.x: settingsBox.width / 2
                origin.y: settingsBox.height / 2
            }

            // 拦截面板内部滚轮
            MouseArea {
                anchors.fill: parent
                preventStealing: true
                onWheel: function (wheel) { wheel.accepted = true }
            }

            Item {
                anchors.fill: parent

                // ---------- 标题栏 ----------
                Item {
                    id: settingsHeader
                    x: 24
                    y: 4
                    width: parent.width - 48
                    height: 58

                    Row {
                        anchors.left: parent.left
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 10
                        Image {
                            anchors.verticalCenter: parent.verticalCenter
                            source: "file:///" + res.replace(/\\/g, "/") + "/icons/svg/" + root.theme + "/settings.svg"
                            sourceSize: Qt.size(20, 20)
                        }
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: tr("设置")
                            font.pixelSize: 21
                            font.weight: Font.DemiBold
                            color: root.tMain
                        }
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            visible: settingsPanel.dirty
                            text: tr("有未保存的更改")
                            font.pixelSize: 11
                            color: "#F59E0B"
                        }
                    }

                    Rectangle {
                        width: 30
                        height: 30
                        radius: 15
                        color: closePanelArea.containsMouse ? root.tGlassH : root.tGlass
                        border.width: 1
                        border.color: root.tGlassB
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        Behavior on color { ColorAnimation { duration: 160 } }
                        Image {
                            anchors.centerIn: parent
                            source: "file:///" + res.replace(/\\/g, "/") + "/icons/svg/" + root.theme + "/close.svg"
                            sourceSize: Qt.size(13, 13)
                        }
                        MouseArea {
                            id: closePanelArea
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            hoverEnabled: true
                            onClicked: settingsPanel.close()
                        }
                    }
                }

                Rectangle {
                    x: 16
                    y: 63
                    width: parent.width - 32
                    height: 1
                    color: root.tDiv
                }

                // ---------- 左导航 + 右内容 ----------
                Row {
                    x: 16
                    y: 72
                    width: parent.width - 32
                    height: parent.height - 88

                    // 左侧导航栏（内层玻璃薄片）
                    Item {
                        id: settingsSidebar
                        width: 216
                        height: parent.height

                        Rectangle {
                            anchors.fill: parent
                            radius: 16
                            color: root.light ? "#2EFFFFFF" : "#12FFFFFF"
                            border.width: 1
                            border.color: root.light ? "#3DFFFFFF" : "#1AFFFFFF"
                            Rectangle {
                                anchors.fill: parent
                                anchors.margins: 1
                                radius: 15
                                color: "transparent"
                                border.width: 1
                                border.color: root.light ? "#59FFFFFF" : "#14FFFFFF"
                            }
                        }

                        Column {
                            x: 10
                            y: 10
                            width: parent.width - 20
                            spacing: 6
                            Repeater {
                                model: settingsPanel.navItems
                                delegate: Rectangle {
                                    objectName: "settingsNav_" + modelData.key
                                    width: parent.width
                                    height: 44
                                    radius: 12
                                    property bool active: settingsPanel.page === modelData.key
                                    property bool hov: navArea.containsMouse
                                    color: active ? (root.light ? "#D91E6FD9" : "#CC3B82F6")
                                                  : (hov ? root.tGlassH : "transparent")
                                    border.width: active ? 1 : 0
                                    border.color: active ? "#8FD8FF" : "transparent"
                                    Behavior on color { ColorAnimation { duration: 160 } }

                                    Rectangle {
                                        width: 3
                                        height: 18
                                        radius: 1.5
                                        anchors.left: parent.left
                                        anchors.leftMargin: 7
                                        anchors.verticalCenter: parent.verticalCenter
                                        color: active ? "#FFFFFF" : "#7DD3FC"
                                        opacity: active ? 0.9 : 0.0
                                    }
                                    Text {
                                        anchors.left: parent.left
                                        anchors.leftMargin: 20
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: tr(modelData.label)
                                        font.pixelSize: 13
                                        font.weight: active ? Font.DemiBold : Font.Normal
                                        color: active ? "#FFFFFF" : root.tMain
                                    }
                                    MouseArea {
                                        id: navArea
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: settingsPanel.goPage(modelData.key)
                                    }
                                }
                            }
                        }

                        // 左下：状态 + 保存
                        Column {
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.bottom: parent.bottom
                            anchors.margins: 10
                            spacing: 8

                            Text {
                                width: parent.width
                                height: 16
                                horizontalAlignment: Text.AlignHCenter
                                verticalAlignment: Text.AlignVCenter
                                text: settingsPanel.savedFlash ? tr("✓ 保存成功")
                                      : (settingsPanel.dirty ? tr("● 有未保存的更改")
                                                             : tr("更改仅在保存后生效"))
                                font.pixelSize: 11
                                color: settingsPanel.savedFlash ? "#34D399"
                                       : (settingsPanel.dirty ? "#F59E0B" : root.tSub4)
                            }

                            Rectangle {
                                id: saveBtn
                                objectName: "settingsSaveBtn"
                                width: parent.width
                                height: 40
                                radius: 20
                                border.width: 1
                                border.color: "#8FD8FF"
                                scale: saveArea.hov ? 1.02 : 1.0
                                gradient: Gradient {
                                    GradientStop { position: 0; color: saveArea.hov ? "#E660A5FA" : "#CC3B82F6" }
                                    GradientStop { position: 1; color: saveArea.hov ? "#CC2563EB" : "#992561EB" }
                                }
                                Behavior on scale { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }
                                Rectangle {
                                    anchors.fill: parent
                                    anchors.margins: 1
                                    radius: 19
                                    color: "transparent"
                                    border.width: 1
                                    border.color: "#66FFFFFF"
                                }
                                Text {
                                    anchors.centerIn: parent
                                    text: tr("保存配置")
                                    font.pixelSize: 13
                                    font.weight: Font.DemiBold
                                    color: "#FFFFFF"
                                }
                                MouseArea {
                                    id: saveArea
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    hoverEnabled: true
                                    onClicked: settingsPanel.save()
                                }
                                TipBubble { text: tr("保存后生效"); hovered: saveArea.containsMouse; theme: root.theme }
                            }
                        }
                    }

                    Rectangle {
                        width: 1
                        height: parent.height - 12
                        anchors.verticalCenter: parent.verticalCenter
                        color: root.tDiv
                    }

                    // 右侧内容区
                    Flickable {
                        id: settingsFlick
                        objectName: "settingsFlick"
                        width: parent.width - settingsSidebar.width - 1
                        height: parent.height
                        contentWidth: width
                        contentHeight: (settingsPanel.page === "general" ? generalBody.height
                                       : settingsPanel.page === "data" ? dataBody.height
                                       : settingsPanel.page === "widget" ? widgetBody.height
                                       : settingsPanel.page === "anim" ? animBody.height
                                       : settingsPanel.page === "ai" ? aiSettingsBody.height
                                       : aboutBody.height) + 36
                        clip: true
                        boundsBehavior: Flickable.StopAtBounds
                        flickDeceleration: 3600

                        // ---------- 通用 ----------
                        Column {
                            id: generalBody
                            visible: settingsPanel.page === "general"
                            x: 24
                            y: 16
                            width: settingsFlick.width - 48
                            spacing: 18

                            Text {
                                text: tr("通用")
                                font.pixelSize: 22
                                font.weight: Font.DemiBold
                                color: root.tMain
                            }

                            // 外观主题
                            Column {
                                spacing: 8
                                Text { text: tr("外观主题"); font.pixelSize: 12; color: root.tSub1 }
                                Row {
                                    spacing: 8
                                    Repeater {
                                        model: ["dark", "light"]
                                        delegate: Rectangle {
                                            property bool active: settingsPanel.themeDraft === modelData
                                            property bool hov: themeArea.containsMouse
                                            width: 112; height: 34; radius: 17
                                            color: active ? "#3B82F6" : (hov ? root.tGlassH : root.tGlass)
                                            border.width: 1
                                            border.color: active ? "#8FD8FF" : root.tChromeBd
                                            Behavior on color { ColorAnimation { duration: 160 } }
                                            Rectangle {
                                                anchors.fill: parent; anchors.margins: 1; radius: 16
                                                color: "transparent"; border.width: 1
                                                border.color: active ? "#80FFFFFF" : (root.light ? "#70FFFFFF" : "#24FFFFFF")
                                            }
                                            Text {
                                                anchors.centerIn: parent
                                                text: modelData === "dark" ? tr("深色") : tr("浅色")
                                                font.pixelSize: 12
                                                color: active ? "#FFFFFF" : root.tMain
                                            }
                                            MouseArea {
                                                id: themeArea
                                                anchors.fill: parent
                                                cursorShape: Qt.PointingHandCursor
                                                hoverEnabled: true
                                                onClicked: {
                                                    settingsPanel.themeDraft = modelData
                                                    settingsPanel.markDirty()
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            // 界面语言（名称按各自语言书写，不参与翻译）
                            Column {
                                spacing: 8
                                Text { text: tr("界面语言"); font.pixelSize: 12; color: root.tSub1 }
                                Row {
                                    spacing: 8
                                    Repeater {
                                        model: [["zh-CN", "简体中文"], ["zh-TW", "繁體中文"], ["en", "English"]]
                                        delegate: Rectangle {
                                            property bool active: settingsPanel.languageDraft === modelData[0]
                                            property bool hov: languageArea.containsMouse
                                            width: 108; height: 34; radius: 17
                                            color: active ? "#6366F1" : (hov ? root.tGlassH : root.tGlass)
                                            border.width: 1
                                            border.color: active ? "#A5B4FC" : root.tChromeBd
                                            Behavior on color { ColorAnimation { duration: 160 } }
                                            Rectangle {
                                                anchors.fill: parent; anchors.margins: 1; radius: 16
                                                color: "transparent"; border.width: 1
                                                border.color: active ? "#80FFFFFF" : (root.light ? "#70FFFFFF" : "#24FFFFFF")
                                            }
                                            Text {
                                                anchors.centerIn: parent
                                                text: modelData[1]
                                                font.pixelSize: 12
                                                color: active ? "#FFFFFF" : root.tMain
                                            }
                                            MouseArea {
                                                id: languageArea
                                                anchors.fill: parent
                                                cursorShape: Qt.PointingHandCursor
                                                hoverEnabled: true
                                                onClicked: {
                                                    settingsPanel.languageDraft = modelData[0]
                                                    settingsPanel.markDirty()
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            // 温度单位
                            Column {
                                spacing: 8
                                Text { text: tr("温度单位"); font.pixelSize: 12; color: root.tSub1 }
                                Row {
                                    spacing: 8
                                    Repeater {
                                        model: ["C", "F"]
                                        delegate: Rectangle {
                                            property bool active: settingsPanel.tempUnit === modelData
                                            property bool hov: unitArea.containsMouse
                                            width: 126; height: 34; radius: 17
                                            color: active ? "#8B5CF6" : (hov ? root.tGlassH : root.tGlass)
                                            border.width: 1
                                            border.color: active ? "#C4B5FD" : root.tChromeBd
                                            Behavior on color { ColorAnimation { duration: 160 } }
                                            Rectangle {
                                                anchors.fill: parent; anchors.margins: 1; radius: 16
                                                color: "transparent"; border.width: 1
                                                border.color: active ? "#80FFFFFF" : (root.light ? "#70FFFFFF" : "#24FFFFFF")
                                            }
                                            Text {
                                                anchors.centerIn: parent
                                                text: modelData === "C" ? tr("摄氏度 °C") : tr("华氏度 °F")
                                                font.pixelSize: 12
                                                color: active ? "#FFFFFF" : root.tMain
                                            }
                                            MouseArea {
                                                id: unitArea
                                                anchors.fill: parent
                                                cursorShape: Qt.PointingHandCursor
                                                hoverEnabled: true
                                                onClicked: {
                                                    settingsPanel.tempUnit = modelData
                                                    settingsPanel.markDirty()
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            Item { width: 1; height: 6 }
                        }

                        // ---------- 数据与更新 ----------
                        Column {
                            id: dataBody
                            visible: settingsPanel.page === "data"
                            x: 24
                            y: 16
                            width: settingsFlick.width - 48
                            spacing: 20

                            Text {
                                text: tr("数据与更新")
                                font.pixelSize: 22
                                font.weight: Font.DemiBold
                                color: root.tMain
                            }

                            Grid {
                                width: parent.width
                                columns: 2
                                columnSpacing: 20
                                rowSpacing: 20

                                // 刷新频率
                                Item {
                                    width: (dataBody.width - 20) / 2
                                    height: 62
                                    Column {
                                        anchors.fill: parent
                                        spacing: 8
                                        Text { text: tr("天气数据刷新"); font.pixelSize: 12; color: root.tSub1 }
                                        Row {
                                            spacing: 6
                                            Repeater {
                                                model: [5, 10, 30, 60]
                                                delegate: Rectangle {
                                                    property bool active: settingsPanel.refreshMin === modelData
                                                    property bool hov: refreshArea.containsMouse
                                                    width: 72; height: 34; radius: 17
                                                    color: active ? "#3B82F6" : (hov ? root.tGlassH : root.tGlass)
                                                    border.width: 1
                                                    border.color: active ? "#8FD8FF" : root.tChromeBd
                                                    Behavior on color { ColorAnimation { duration: 160 } }
                                                    Rectangle {
                                                        anchors.fill: parent; anchors.margins: 1; radius: 16
                                                        color: "transparent"; border.width: 1
                                                        border.color: active ? "#80FFFFFF" : (root.light ? "#70FFFFFF" : "#24FFFFFF")
                                                    }
                                                    Text {
                                                        anchors.centerIn: parent
                                                        text: modelData + tr("分钟")
                                                        font.pixelSize: 11
                                                        color: active ? "#FFFFFF" : root.tMain
                                                    }
                                                    MouseArea {
                                                        id: refreshArea
                                                        anchors.fill: parent
                                                        cursorShape: Qt.PointingHandCursor
                                                        hoverEnabled: true
                                                        onClicked: {
                                                            settingsPanel.refreshMin = modelData
                                                            settingsPanel.markDirty()
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }

                                // 预警更新频率
                                Item {
                                    width: (dataBody.width - 20) / 2
                                    height: 62
                                    Column {
                                        anchors.fill: parent
                                        spacing: 8
                                        Text { text: tr("预警信息更新"); font.pixelSize: 12; color: root.tSub1 }
                                        Row {
                                            spacing: 6
                                            Repeater {
                                                model: [10, 30, 60]
                                                delegate: Rectangle {
                                                    property bool active: settingsPanel.alarmMin === modelData
                                                    property bool hov: alarmArea.containsMouse
                                                    width: 86; height: 34; radius: 17
                                                    color: active ? "#F59E0B" : (hov ? root.tGlassH : root.tGlass)
                                                    border.width: 1
                                                    border.color: active ? "#FCD34D" : root.tChromeBd
                                                    Behavior on color { ColorAnimation { duration: 160 } }
                                                    Rectangle {
                                                        anchors.fill: parent; anchors.margins: 1; radius: 16
                                                        color: "transparent"; border.width: 1
                                                        border.color: active ? "#80FFFFFF" : (root.light ? "#70FFFFFF" : "#24FFFFFF")
                                                    }
                                                    Text {
                                                        anchors.centerIn: parent
                                                        text: modelData + tr("分钟")
                                                        font.pixelSize: 11
                                                        color: active ? "#FFFFFF" : root.tMain
                                                    }
                                                    MouseArea {
                                                        id: alarmArea
                                                        anchors.fill: parent
                                                        cursorShape: Qt.PointingHandCursor
                                                        hoverEnabled: true
                                                        onClicked: {
                                                            settingsPanel.alarmMin = modelData
                                                            settingsPanel.markDirty()
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }

                                // 连接超时
                                Item {
                                    width: (dataBody.width - 20) / 2
                                    height: 62
                                    Column {
                                        anchors.fill: parent
                                        spacing: 8
                                        Text { text: tr("网络连接超时"); font.pixelSize: 12; color: root.tSub1 }
                                        Row {
                                            spacing: 6
                                            Repeater {
                                                model: [10, 15, 20, 30]
                                                delegate: Rectangle {
                                                    property bool active: settingsPanel.timeoutSec === modelData
                                                    property bool hov: timeoutArea.containsMouse
                                                    width: 72; height: 34; radius: 17
                                                    color: active ? "#10B981" : (hov ? root.tGlassH : root.tGlass)
                                                    border.width: 1
                                                    border.color: active ? "#6EE7B7" : root.tChromeBd
                                                    Behavior on color { ColorAnimation { duration: 160 } }
                                                    Rectangle {
                                                        anchors.fill: parent; anchors.margins: 1; radius: 16
                                                        color: "transparent"; border.width: 1
                                                        border.color: active ? "#80FFFFFF" : (root.light ? "#70FFFFFF" : "#24FFFFFF")
                                                    }
                                                    Text {
                                                        anchors.centerIn: parent
                                                        text: modelData + tr("秒")
                                                        font.pixelSize: 11
                                                        color: active ? "#FFFFFF" : root.tMain
                                                    }
                                                    MouseArea {
                                                        id: timeoutArea
                                                        anchors.fill: parent
                                                        cursorShape: Qt.PointingHandCursor
                                                        hoverEnabled: true
                                                        onClicked: {
                                                            settingsPanel.timeoutSec = modelData
                                                            settingsPanel.markDirty()
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }

                                // 备用数据源
                                Item {
                                    width: (dataBody.width - 20) / 2
                                    height: 62
                                    Column {
                                        anchors.fill: parent
                                        spacing: 8
                                        Text { text: tr("连接失败备用源"); font.pixelSize: 12; color: root.tSub1 }
                                        Row {
                                            spacing: 6
                                            Repeater {
                                                model: ["auto", "wttr", "chinacom"]
                                                delegate: Rectangle {
                                                    property bool active: settingsPanel.backupSource === modelData
                                                    property bool hov: backupArea.containsMouse
                                                    width: 96; height: 34; radius: 17
                                                    color: active ? "#10B981" : (hov ? root.tGlassH : root.tGlass)
                                                    border.width: 1
                                                    border.color: active ? "#6EE7B7" : root.tChromeBd
                                                    Behavior on color { ColorAnimation { duration: 160 } }
                                                    Rectangle {
                                                        anchors.fill: parent; anchors.margins: 1; radius: 16
                                                        color: "transparent"; border.width: 1
                                                        border.color: active ? "#80FFFFFF" : (root.light ? "#70FFFFFF" : "#24FFFFFF")
                                                    }
                                                    Text {
                                                        anchors.centerIn: parent
                                                        text: modelData === "auto" ? tr("自动")
                                                              : (modelData === "wttr" ? "wttr.in" : tr("中国天气网"))
                                                        font.pixelSize: 11
                                                        color: active ? "#FFFFFF" : root.tMain
                                                    }
                                                    MouseArea {
                                                        id: backupArea
                                                        anchors.fill: parent
                                                        cursorShape: Qt.PointingHandCursor
                                                        hoverEnabled: true
                                                        onClicked: {
                                                            settingsPanel.backupSource = modelData
                                                            settingsPanel.markDirty()
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            // 多源时效差异说明
                            Column {
                                width: parent.width
                                spacing: 6
                                Text {
                                    text: tr("预报天数与数据源")
                                    font.pixelSize: 12
                                    font.weight: Font.DemiBold
                                    color: root.tMain
                                }
                                Text {
                                    width: parent.width
                                    text: tr("15 天预报由 Open-Meteo、ECMWF、wttr.in、和风四路加权平均。其中 wttr.in 只提供前 3 天、和风只提供前 7 天，Open-Meteo 与 ECMWF 覆盖全部 16 天。因此第 8 天往后参与加权的源更少，数值会比前几天更“整齐”，参考价值也相应下降。")
                                    font.pixelSize: 11
                                    lineHeight: 1.35
                                    color: root.tSub3
                                    wrapMode: Text.WordWrap
                                }
                            }

                            Item { width: 1; height: 6 }
                        }

                        // ---------- 桌面小组件 ----------
                        Column {
                            id: widgetBody
                            visible: settingsPanel.page === "widget"
                            x: 24
                            y: 16
                            width: settingsFlick.width - 48
                            spacing: 16

                            Item {
                                width: parent.width
                                height: 30
                                Text {
                                    anchors.left: parent.left
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: tr("桌面小组件")
                                    font.pixelSize: 22
                                    font.weight: Font.DemiBold
                                    color: root.tMain
                                }
                            }

                            Text {
                                width: parent.width
                                text: tr("贴在屏幕右上角的小窗，只占一小块桌面，不挡正常工作。")
                                font.pixelSize: 12
                                color: root.tSub2
                                wrapMode: Text.WordWrap
                            }

                            // 开关
                            Rectangle {
                                width: parent.width
                                height: 62
                                radius: 16
                                color: root.tGlass
                                border.width: 1
                                border.color: root.tChromeBd
                                Rectangle {
                                    anchors.fill: parent; anchors.margins: 1; radius: 15
                                    color: "transparent"; border.width: 1
                                    border.color: root.light ? "#70FFFFFF" : "#24FFFFFF"
                                }
                                Column {
                                    anchors.left: parent.left
                                    anchors.leftMargin: 14
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 3
                                    Text {
                                        text: tr("在桌面显示小组件")
                                        font.pixelSize: 13
                                        color: root.tMain
                                    }
                                    Text {
                                        text: tr("关掉后小组件立即隐藏，重启也不会出现")
                                        font.pixelSize: 11
                                        color: root.tSub4
                                    }
                                }
                                Rectangle {
                                    anchors.right: parent.right
                                    anchors.rightMargin: 12
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 46; height: 26; radius: 13
                                    color: settingsPanel.widgetEnabledDraft ? "#CC3B82F6" : (root.light ? "#9AA7B8" : "#9955637E")
                                    border.width: 1
                                    border.color: settingsPanel.widgetEnabledDraft ? "#B37DD3FC" : root.tChromeBdH
                                    Behavior on color { ColorAnimation { duration: 180 } }
                                    Rectangle {
                                        anchors.fill: parent; anchors.margins: 1; radius: 12
                                        color: "transparent"; border.width: 1; border.color: "#40FFFFFF"
                                    }
                                    Rectangle {
                                        width: 20; height: 20; radius: 10
                                        x: settingsPanel.widgetEnabledDraft ? 23 : 3
                                        y: 3
                                        color: "#F5FAFF"
                                        border.width: 1
                                        border.color: "#FFFFFF"
                                        Behavior on x { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            settingsPanel.widgetEnabledDraft = !settingsPanel.widgetEnabledDraft
                                            settingsPanel.markDirty()
                                        }
                                    }
                                }
                            }

                            // 交互说明
                            Rectangle {
                                width: parent.width
                                height: 152
                                radius: 16
                                color: root.tGlass
                                border.width: 1
                                border.color: root.tChromeBd
                                Column {
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.top: parent.top
                                    anchors.margins: 14
                                    spacing: 7
                                    Text {
                                        text: tr("交互方式")
                                        font.pixelSize: 12
                                        font.weight: Font.DemiBold
                                        color: root.tMain
                                    }
                                    Text {
                                        width: parent.width
                                        text: tr("· 鼠标停在上面：展开成完整卡片，显示当前温度、体感、今日高低温、湿度、风速与降水概率\n· 鼠标移开：自动收起成小胶囊，不占地方\n· 单击：打开天气主界面（只在“关闭后收到托盘”时可用）\n· 位置：默认贴屏幕右上角，展开时跟随鼠标浮起一层光晕")
                                        font.pixelSize: 11
                                        lineHeight: 1.4
                                        color: root.tSub3
                                        wrapMode: Text.WordWrap
                                    }
                                }
                            }

                            // 关闭按钮行为
                            Column {
                                width: parent.width
                                spacing: 8
                                Text {
                                    text: tr("点击右上角关闭时")
                                    font.pixelSize: 12
                                    color: root.tSub1
                                }
                                Row {
                                    spacing: 8
                                    Repeater {
                                        model: [["tray", "收到托盘"], ["quit", "完全退出"]]
                                        delegate: Rectangle {
                                            property bool active: settingsPanel.closeActionDraft === modelData[0]
                                            property bool hov: closeOptArea.containsMouse
                                            width: 126; height: 34; radius: 17
                                            color: active ? "#0EA5E9" : (hov ? root.tGlassH : root.tGlass)
                                            border.width: 1
                                            border.color: active ? "#7DD3FC" : root.tChromeBd
                                            Behavior on color { ColorAnimation { duration: 160 } }
                                            Rectangle {
                                                anchors.fill: parent; anchors.margins: 1; radius: 16
                                                color: "transparent"; border.width: 1
                                                border.color: active ? "#80FFFFFF" : (root.light ? "#70FFFFFF" : "#24FFFFFF")
                                            }
                                            Text {
                                                anchors.centerIn: parent
                                                text: tr(modelData[1])
                                                font.pixelSize: 12
                                                color: active ? "#FFFFFF" : root.tMain
                                            }
                                            MouseArea {
                                                id: closeOptArea
                                                anchors.fill: parent
                                                cursorShape: Qt.PointingHandCursor
                                                hoverEnabled: true
                                                onClicked: {
                                                    settingsPanel.closeActionDraft = modelData[0]
                                                    settingsPanel.markDirty()
                                                }
                                            }
                                        }
                                    }
                                }
                                Text {
                                    width: parent.width
                                    text: tr("第一次点关闭会询问一次，之后按这里的选择直接执行，不再弹窗。选“收到托盘”时，托盘图标和桌面小组件都能唤回主界面；想彻底退出，随时点下面的按钮。")
                                    font.pixelSize: 11
                                    lineHeight: 1.35
                                    color: root.tSub4
                                    wrapMode: Text.WordWrap
                                }
                            }

                            // 立即退出
                            Rectangle {
                                width: 148
                                height: 36
                                radius: 18
                                color: quitNowArea.containsMouse ? (root.light ? "#1AEF4444" : "#33EF4444")
                                                                 : (root.light ? "#0FEF4444" : "#26EF4444")
                                border.width: 1
                                border.color: "#66EF4444"
                                Behavior on color { ColorAnimation { duration: 140 } }
                                Text {
                                    anchors.centerIn: parent
                                    text: tr("立即退出应用")
                                    font.pixelSize: 12
                                    color: "#EF4444"
                                }
                                MouseArea {
                                    id: quitNowArea
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        try { backend.quitApp() } catch (e) { Qt.quit() }
                                    }
                                }
                            }

                            Item { width: 1; height: 6 }
                        }

                        // ---------- 动画效果（二级页面） ----------
                        Column {
                            id: animBody
                            visible: settingsPanel.page === "anim"
                            x: 24
                            y: 16
                            width: settingsFlick.width - 48
                            spacing: 16

                            Item {
                                width: parent.width
                                height: 30
                                Text {
                                    anchors.left: parent.left
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: tr("动画效果")
                                    font.pixelSize: 22
                                    font.weight: Font.DemiBold
                                    color: root.tMain
                                }
                                Text {
                                    id: animBack
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: tr("‹ 返回设置")
                                    font.pixelSize: 12
                                    color: animBackArea.containsMouse ? root.tMain : root.tSub2
                                    MouseArea {
                                        id: animBackArea
                                        anchors.fill: parent
                                        anchors.margins: -6
                                        cursorShape: Qt.PointingHandCursor
                                        hoverEnabled: true
                                        onClicked: settingsPanel.goPage("general")
                                    }
                                }
                            }

                            // 液态玻璃设计说明
                            Rectangle {
                                width: parent.width
                                radius: 16
                                color: root.light ? "#8CDCEBFF" : "#663B82F6"
                                border.width: 1
                                border.color: root.light ? "#6A1E6FD9" : "#7DD3FC"
                                height: glassInfo.height + 36
                                Rectangle {
                                    anchors.fill: parent
                                    anchors.margins: 1
                                    radius: 15
                                    color: "transparent"
                                    border.width: 1
                                    border.color: root.light ? "#80FFFFFF" : "#3AFFFFFF"
                                }
                                Column {
                                    id: glassInfo
                                    objectName: "glassInfo"
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.top: parent.top
                                    anchors.topMargin: 18
                                    anchors.margins: 18
                                    spacing: 5
                                    Text { text: tr("液态玻璃设计"); font.pixelSize: 13; font.weight: Font.DemiBold; color: root.tMain }
                                    Text {
                                        text: tr("玻璃卡片采用圆角折射、边缘高光与局部镜面光斑；面板内所有按钮均为液态玻璃质感。动画参数在下方调节，点击“保存配置”后生效。")
                                        width: parent.width
                                        wrapMode: Text.WordWrap
                                        lineHeight: 1.4
                                        font.pixelSize: 11
                                        color: root.tSub1
                                    }
                                }
                            }

                            // 玻璃浮动 / 鼠标跟随：横向并排
                            Row {
                                width: parent.width
                                spacing: 12

                                Rectangle {
                                    width: (parent.width - 12) / 2
                                    height: 52
                                    radius: 16
                                    border.width: 1
                                    border.color: root.tChromeBdH
                                    gradient: Gradient {
                                        GradientStop { position: 0; color: root.light ? "#6EFFFFFF" : "#2AFFFFFF" }
                                        GradientStop { position: 1; color: root.light ? "#38FFFFFF" : "#10FFFFFF" }
                                    }
                                    Rectangle {
                                        anchors.fill: parent; anchors.margins: 1; radius: 15
                                        color: "transparent"; border.width: 1
                                        border.color: root.light ? "#70FFFFFF" : "#24FFFFFF"
                                    }
                                    Text {
                                        anchors.left: parent.left
                                        anchors.leftMargin: 14
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: tr("是否启用玻璃浮动")
                                        font.pixelSize: 12
                                        color: root.tMain
                                    }
                                    Rectangle {
                                        id: floatSwitch
                                        anchors.right: parent.right
                                        anchors.rightMargin: 12
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: 46; height: 26; radius: 13
                                        color: settingsPanel.glassFloatDraft ? "#CC3B82F6" : (root.light ? "#9AA7B8" : "#9955637E")
                                        border.width: 1
                                        border.color: settingsPanel.glassFloatDraft ? "#B37DD3FC" : root.tChromeBdH
                                        Behavior on color { ColorAnimation { duration: 180 } }
                                        Rectangle {
                                            anchors.fill: parent; anchors.margins: 1; radius: 12
                                            color: "transparent"; border.width: 1; border.color: "#40FFFFFF"
                                        }
                                        Rectangle {
                                            width: 20; height: 20; radius: 10
                                            x: settingsPanel.glassFloatDraft ? 23 : 3
                                            y: 3
                                            color: "#F5FAFF"
                                            border.width: 1
                                            border.color: "#FFFFFF"
                                            Behavior on x { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                                        }
                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                settingsPanel.glassFloatDraft = !settingsPanel.glassFloatDraft
                                                settingsPanel.markDirty()
                                            }
                                        }
                                    }
                                }

                                Rectangle {
                                    width: (parent.width - 12) / 2
                                    height: 52
                                    radius: 16
                                    border.width: 1
                                    border.color: root.tChromeBdH
                                    gradient: Gradient {
                                        GradientStop { position: 0; color: root.light ? "#6EFFFFFF" : "#2AFFFFFF" }
                                        GradientStop { position: 1; color: root.light ? "#38FFFFFF" : "#10FFFFFF" }
                                    }
                                    Rectangle {
                                        anchors.fill: parent; anchors.margins: 1; radius: 15
                                        color: "transparent"; border.width: 1
                                        border.color: root.light ? "#70FFFFFF" : "#24FFFFFF"
                                    }
                                    Text {
                                        anchors.left: parent.left
                                        anchors.leftMargin: 14
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: tr("鼠标跟随")
                                        font.pixelSize: 12
                                        color: root.tMain
                                    }
                                    Rectangle {
                                        id: followSwitch
                                        anchors.right: parent.right
                                        anchors.rightMargin: 12
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: 46; height: 26; radius: 13
                                        color: settingsPanel.mouseFollowDraft ? "#CC3B82F6" : (root.light ? "#9AA7B8" : "#9955637E")
                                        border.width: 1
                                        border.color: settingsPanel.mouseFollowDraft ? "#B37DD3FC" : root.tChromeBdH
                                        Behavior on color { ColorAnimation { duration: 180 } }
                                        Rectangle {
                                            anchors.fill: parent; anchors.margins: 1; radius: 12
                                            color: "transparent"; border.width: 1; border.color: "#40FFFFFF"
                                        }
                                        Rectangle {
                                            width: 20; height: 20; radius: 10
                                            x: settingsPanel.mouseFollowDraft ? 23 : 3
                                            y: 3
                                            color: "#F5FAFF"
                                            border.width: 1
                                            border.color: "#FFFFFF"
                                            Behavior on x { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                                        }
                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                settingsPanel.mouseFollowDraft = !settingsPanel.mouseFollowDraft
                                                settingsPanel.markDirty()
                                            }
                                        }
                                    }
                                }
                            }

                            // 鼠标跟随亮度：无极调节
                            Column {
                                width: parent.width
                                spacing: 8
                                opacity: settingsPanel.mouseFollowDraft ? 1.0 : 0.45
                                Item {
                                    width: parent.width
                                    height: 18
                                    Text {
                                        anchors.left: parent.left
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: tr("鼠标跟随亮度")
                                        font.pixelSize: 12
                                        color: root.tSub1
                                    }
                                    Text {
                                        anchors.right: parent.right
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: Math.round(settingsPanel.hoverBrightness * 100) + "%"
                                        font.pixelSize: 12
                                        color: root.tSub2
                                    }
                                }
                                Slider {
                                    id: brightnessSlider
                                    width: parent.width
                                    height: 40
                                    implicitHeight: 40
                                    from: 0.0
                                    to: 2.0
                                    stepSize: 0.01
                                    value: settingsPanel.hoverBrightness
                                    enabled: settingsPanel.mouseFollowDraft
                                    background: Rectangle {
                                        x: brightnessSlider.leftPadding
                                        y: brightnessSlider.topPadding + brightnessSlider.availableHeight / 2 - height / 2
                                        width: brightnessSlider.availableWidth
                                        height: 6
                                        radius: 3
                                        color: root.light ? "#3C1C2B4A" : "#3AFFFFFF"
                                        border.width: 1
                                        border.color: root.tChromeBdH
                                        Rectangle {
                                            width: brightnessSlider.visualPosition * parent.width
                                            height: parent.height
                                            radius: 3
                                            color: "#C03B82F6"
                                        }
                                    }
                                    handle: Rectangle {
                                        x: brightnessSlider.leftPadding + brightnessSlider.visualPosition * brightnessSlider.availableWidth - width / 2
                                        y: brightnessSlider.topPadding + brightnessSlider.availableHeight / 2 - height / 2
                                        width: 20; height: 20; radius: 10
                                        color: "#F5FAFF"
                                        border.width: 1
                                        border.color: "#FFFFFF"
                                    }
                                    onValueChanged: {
                                        if (value === settingsPanel.hoverBrightness) return
                                        settingsPanel.hoverBrightness = value
                                        settingsPanel.markDirty()
                                    }
                                }
                            }

                            // 玻璃折射强度：无级调节 + 实时预览
                            Rectangle {
                                width: parent.width
                                height: refractCol.height + 28
                                radius: 16
                                color: root.light ? "#52FFFFFF" : "#1CFFFFFF"
                                border.width: 1
                                border.color: root.tChromeBdH
                                Rectangle {
                                    anchors.fill: parent; anchors.margins: 1; radius: 15
                                    color: "transparent"; border.width: 1
                                    border.color: root.light ? "#70FFFFFF" : "#20FFFFFF"
                                }
                                Column {
                                    id: refractCol
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.top: parent.top
                                    anchors.margins: 14
                                    spacing: 8

                                    Item {
                                        width: parent.width
                                        height: 20
                                        Text {
                                            anchors.left: parent.left
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: tr("玻璃折射强度")
                                            font.pixelSize: 13
                                            font.weight: Font.DemiBold
                                            color: root.tMain
                                        }
                                        Text {
                                            anchors.right: parent.right
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: Math.round(settingsPanel.glassRefractionDraft) + " / 60"
                                            font.pixelSize: 12
                                            color: root.tSub2
                                        }
                                    }

                                    Text {
                                        text: tr("0（无折射）– 60（强折射） · 默认 20")
                                        font.pixelSize: 11
                                        color: root.tSub3
                                    }

                                    Slider {
                                        id: refractionSlider
                                        objectName: "refractionSlider"
                                        width: parent.width
                                        height: 40
                                        implicitHeight: 40
                                        from: 0.0
                                        to: 60.0
                                        stepSize: 0.0
                                        value: settingsPanel.glassRefractionDraft
                                        background: Rectangle {
                                            x: refractionSlider.leftPadding
                                            y: refractionSlider.topPadding + refractionSlider.availableHeight / 2 - height / 2
                                            width: refractionSlider.availableWidth
                                            height: 8
                                            radius: 4
                                            color: root.light ? "#3C1C2B4A" : "#3AFFFFFF"
                                            border.width: 1
                                            border.color: root.tChromeBdH
                                            Rectangle {
                                                width: refractionSlider.visualPosition * parent.width
                                                height: parent.height
                                                radius: 4
                                                gradient: Gradient {
                                                    GradientStop { position: 0; color: "#67E8F9" }
                                                    GradientStop { position: 1; color: "#3B82F6" }
                                                }
                                            }
                                            // 默认值 20 的刻度
                                            Rectangle {
                                                x: (20 / 60) * parent.width - 0.5
                                                y: -2
                                                width: 1
                                                height: parent.height + 4
                                                color: "#80FFFFFF"
                                            }
                                        }
                                        handle: Rectangle {
                                            x: refractionSlider.leftPadding + refractionSlider.visualPosition * refractionSlider.availableWidth - width / 2
                                            y: refractionSlider.topPadding + refractionSlider.availableHeight / 2 - height / 2
                                            width: 22; height: 22; radius: 11
                                            color: "#F5FAFF"
                                            border.width: 1
                                            border.color: "#B3E0F2FF"
                                            // 玻璃握柄的内缘高光
                                            Rectangle {
                                                anchors.fill: parent; anchors.margins: 2; radius: 9
                                                color: "transparent"; border.width: 1; border.color: "#66FFFFFF"
                                            }
                                        }
                                        onValueChanged: {
                                            if (Math.abs(value - settingsPanel.glassRefractionDraft) < 0.01) return
                                            settingsPanel.glassRefractionDraft = value
                                            // 实时预览：立即作用于面板与所有玻璃卡片
                                            root.glassRefraction = value
                                            settingsPanel.markDirty()
                                        }
                                    }

                                    Text {
                                        text: tr("实时预览：拖动时面板与所有玻璃卡片的边缘折射会立即变化，点击“保存配置”后长期生效。")
                                        width: parent.width
                                        wrapMode: Text.WordWrap
                                        lineHeight: 1.35
                                        font.pixelSize: 11
                                        color: root.tSub3
                                    }
                                }
                            }

                            // 背景动效：静态 / 动态（动态背景已下线，入口先隐藏，代码保留可复原）
                            Column {
                                visible: false
                                spacing: 8
                                Text { text: tr("背景动效"); font.pixelSize: 12; color: root.tSub1 }
                                Row {
                                    spacing: 8
                                    Repeater {
                                        model: [true, false]
                                        delegate: Rectangle {
                                            property bool active: settingsPanel.bgMotionDraft === modelData
                                            property bool hov: bgArea.containsMouse
                                            width: 100; height: 34; radius: 17
                                            color: active ? "#CC2F7CF6" : (hov ? root.tGlassH : root.tGlass)
                                            border.width: 1
                                            border.color: active ? "#93C5FD" : root.tChromeBdH
                                            scale: hov ? 1.03 : 1.0
                                            Behavior on color { ColorAnimation { duration: 160 } }
                                            Behavior on scale { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }
                                            Rectangle {
                                                anchors.fill: parent; anchors.margins: 1; radius: 16
                                                color: "transparent"; border.width: 1
                                                border.color: active ? "#80FFFFFF" : (root.light ? "#70FFFFFF" : "#24FFFFFF")
                                            }
                                            Text {
                                                anchors.centerIn: parent
                                                text: modelData ? tr("动态") : tr("静态")
                                                font.pixelSize: 12
                                                color: active ? "#FFFFFF" : root.tMain
                                            }
                                            MouseArea {
                                                id: bgArea
                                                anchors.fill: parent
                                                cursorShape: Qt.PointingHandCursor
                                                hoverEnabled: true
                                                onClicked: {
                                                    settingsPanel.bgMotionDraft = modelData
                                                    settingsPanel.markDirty()
                                                }
                                            }
                                        }
                                    }
                                }
                                Text {
                                    text: tr("动态：云层、阳光/月光、雨丝、雪花与雾带按当前天气独立飘动，玻璃按 8fps 跟着补抓；静态：画面完全静止，最省电。")
                                    width: parent.width
                                    wrapMode: Text.WordWrap
                                    lineHeight: 1.35
                                    font.pixelSize: 11
                                    color: root.tSub3
                                }
                            }

                            // 整体动画强度（动态背景已下线，入口先隐藏，代码保留可复原）
                            Column {
                                visible: false
                                spacing: 8
                                Text { text: tr("整体动画强度"); font.pixelSize: 12; color: root.tSub1 }
                                Row {
                                    spacing: 8
                                    Repeater {
                                        model: ["full", "simple", "off"]
                                        delegate: Rectangle {
                                            property bool active: settingsPanel.animLevel === modelData
                                            property bool hov: motionArea.containsMouse
                                            width: 100; height: 34; radius: 17
                                            color: active ? "#CCEC4899" : (hov ? root.tGlassH : root.tGlass)
                                            border.width: 1
                                            border.color: active ? "#F9A8D4" : root.tChromeBdH
                                            scale: hov ? 1.03 : 1.0
                                            Behavior on color { ColorAnimation { duration: 160 } }
                                            Behavior on scale { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }
                                            Rectangle {
                                                anchors.fill: parent; anchors.margins: 1; radius: 16
                                                color: "transparent"; border.width: 1
                                                border.color: active ? "#80FFFFFF" : (root.light ? "#70FFFFFF" : "#24FFFFFF")
                                            }
                                            Text {
                                                anchors.centerIn: parent
                                                text: modelData === "full" ? tr("完整") : (modelData === "simple" ? tr("简化") : tr("关闭"))
                                                font.pixelSize: 12
                                                color: active ? "#FFFFFF" : root.tMain
                                            }
                                            MouseArea {
                                                id: motionArea
                                                anchors.fill: parent
                                                cursorShape: Qt.PointingHandCursor
                                                hoverEnabled: true
                                                onClicked: {
                                                    settingsPanel.animLevel = modelData
                                                    settingsPanel.markDirty()
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            Item { width: 1; height: 4 }
                        }

                        // ---------- 设置 AI ----------
                        Column {
                            id: aiSettingsBody
                            visible: settingsPanel.page === "ai"
                            x: 24
                            y: 16
                            width: settingsFlick.width - 48
                            spacing: 14

                            Item {
                                width: parent.width
                                height: 30
                                Text {
                                    anchors.left: parent.left
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: tr("设置 AI")
                                    font.pixelSize: 22
                                    font.weight: Font.DemiBold
                                    color: root.tMain
                                }
                                Text {
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: tr("‹ 返回设置")
                                    font.pixelSize: 12
                                    color: aiBackArea.containsMouse ? root.tMain : root.tSub2
                                    MouseArea {
                                        id: aiBackArea
                                        anchors.fill: parent
                                        anchors.margins: -6
                                        cursorShape: Qt.PointingHandCursor
                                        hoverEnabled: true
                                        onClicked: settingsPanel.goPage("general")
                                    }
                                }
                            }

                            Rectangle {
                                width: parent.width
                                height: aiIntro.height + 36
                                radius: 16
                                color: root.light ? "#8CDCEBFF" : "#663B82F6"
                                border.width: 1
                                border.color: root.light ? "#6A1E6FD9" : "#7DD3FC"
                                Rectangle {
                                    anchors.fill: parent; anchors.margins: 1; radius: 15
                                    color: "transparent"; border.width: 1
                                    border.color: root.light ? "#80FFFFFF" : "#3AFFFFFF"
                                }
                                Column {
                                    id: aiIntro
                                    objectName: "aiIntro"
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.top: parent.top
                                    anchors.topMargin: 18
                                    anchors.margins: 18
                                    spacing: 5
                                    Text { text: tr("AI 天气建议"); font.pixelSize: 13; font.weight: Font.DemiBold; color: root.tMain }
                                    Text {
                                        width: parent.width
                                        text: tr("AI 只读取应用已经聚合好的本机天气数据，不会让模型联网搜索。接口兼容 OpenAI Chat Completions；API Key 仅保存在本机 config.json，界面、日志和汇报都不会显示明文。")
                                        wrapMode: Text.WordWrap
                                        lineHeight: 1.4
                                        font.pixelSize: 11
                                        color: root.tSub1
                                    }
                                }
                            }

                            // 启用开关
                            Rectangle {
                                width: parent.width
                                height: 52
                                radius: 16
                                border.width: 1
                                border.color: root.tChromeBdH
                                gradient: Gradient {
                                    GradientStop { position: 0; color: root.light ? "#6EFFFFFF" : "#2AFFFFFF" }
                                    GradientStop { position: 1; color: root.light ? "#38FFFFFF" : "#10FFFFFF" }
                                }
                                Rectangle {
                                    anchors.fill: parent; anchors.margins: 1; radius: 15
                                    color: "transparent"; border.width: 1
                                    border.color: root.light ? "#70FFFFFF" : "#24FFFFFF"
                                }
                                Text {
                                    anchors.left: parent.left
                                    anchors.leftMargin: 14
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: tr("启用 AI 天气建议")
                                    font.pixelSize: 12
                                    color: root.tMain
                                }
                                Rectangle {
                                    anchors.right: parent.right
                                    anchors.rightMargin: 12
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 46; height: 26; radius: 13
                                    color: settingsPanel.aiEnabledDraft ? "#CC3B82F6" : (root.light ? "#9AA7B8" : "#9955637E")
                                    border.width: 1
                                    border.color: settingsPanel.aiEnabledDraft ? "#B37DD3FC" : root.tChromeBdH
                                    Behavior on color { ColorAnimation { duration: 180 } }
                                    Rectangle {
                                        anchors.fill: parent; anchors.margins: 1; radius: 12
                                        color: "transparent"; border.width: 1; border.color: "#40FFFFFF"
                                    }
                                    Rectangle {
                                        width: 20; height: 20; radius: 10
                                        x: settingsPanel.aiEnabledDraft ? 23 : 3
                                        y: 3
                                        color: "#F5FAFF"
                                        border.width: 1
                                        border.color: "#FFFFFF"
                                        Behavior on x { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            settingsPanel.aiEnabledDraft = !settingsPanel.aiEnabledDraft
                                            settingsPanel.markDirty()
                                        }
                                    }
                                }
                            }

                            // 接口地址 + 端口
                            Row {
                                width: parent.width
                                spacing: 12
                                Column {
                                    width: parent.width - 124
                                    spacing: 6
                                    Text { text: tr("接口地址（Base URL）"); font.pixelSize: 11; color: root.tSub1 }
                                    GlassTextField {
                                        id: aiBaseField
                                        width: parent.width
                                        theme: root.theme
                                        placeholder: "https://open.bigmodel.cn/api/paas/v4"
                                        text: settingsPanel.aiBaseDraft
                                        onEdited: {
                                            settingsPanel.aiBaseDraft = text.trim()
                                            settingsPanel.markDirty()
                                        }
                                    }
                                }
                                Column {
                                    width: 112
                                    spacing: 6
                                    Text { text: tr("端口"); font.pixelSize: 11; color: root.tSub1 }
                                    GlassTextField {
                                        id: aiPortField
                                        width: parent.width
                                        theme: root.theme
                                        placeholder: "443"
                                        validator: IntValidator { bottom: 1; top: 65535 }
                                        text: String(settingsPanel.aiPortDraft)
                                        onEdited: {
                                            var v = parseInt(text)
                                            if (!isNaN(v)) {
                                                settingsPanel.aiPortDraft = Math.max(1, Math.min(65535, v))
                                                settingsPanel.markDirty()
                                            }
                                        }
                                    }
                                }
                            }

                            // 模型 + 超时
                            Row {
                                width: parent.width
                                spacing: 12
                                Column {
                                    width: parent.width - 154
                                    spacing: 6
                                    Text { text: tr("模型名称"); font.pixelSize: 11; color: root.tSub1 }
                                    GlassTextField {
                                        id: aiModelField
                                        width: parent.width
                                        theme: root.theme
                                        placeholder: "glm-4.7-flash"
                                        text: settingsPanel.aiModelDraft
                                        onEdited: {
                                            settingsPanel.aiModelDraft = text.trim()
                                            settingsPanel.markDirty()
                                        }
                                    }
                                }
                                Column {
                                    width: 142
                                    spacing: 6
                                    Text { text: tr("超时（秒）"); font.pixelSize: 11; color: root.tSub1 }
                                    GlassTextField {
                                        id: aiTimeoutField
                                        width: parent.width
                                        theme: root.theme
                                        placeholder: "60"
                                        validator: IntValidator { bottom: 5; top: 300 }
                                        text: String(settingsPanel.aiTimeoutDraft)
                                        onEdited: {
                                            var v = parseInt(text)
                                            if (!isNaN(v)) {
                                                settingsPanel.aiTimeoutDraft = Math.max(5, Math.min(300, v))
                                                settingsPanel.markDirty()
                                            }
                                        }
                                    }
                                }
                            }

                            // API Key
                            Column {
                                width: parent.width
                                spacing: 6
                                Row {
                                    width: parent.width
                                    spacing: 8
                                    Text { text: tr("API Key"); font.pixelSize: 11; color: root.tSub1 }
                                    Text {
                                        text: settingsPanel.aiClearKey ? tr("保存后将清除已保存的密钥")
                                              : (settingsPanel.aiHasKey ? tr("已保存密钥 · 留空保持不变")
                                                                        : tr("未保存密钥（本地服务可留空）"))
                                        font.pixelSize: 10
                                        color: settingsPanel.aiClearKey ? "#F59E0B"
                                               : (settingsPanel.aiHasKey ? "#34D399" : root.tSub4)
                                    }
                                    Text {
                                        visible: settingsPanel.aiClearKey
                                        text: tr("撤销")
                                        font.pixelSize: 10
                                        color: undoArea.containsMouse ? root.tMain : "#7DD3FC"
                                        MouseArea {
                                            id: undoArea
                                            anchors.fill: parent
                                            anchors.margins: -4
                                            cursorShape: Qt.PointingHandCursor
                                            hoverEnabled: true
                                            onClicked: {
                                                settingsPanel.aiClearKey = false
                                                settingsPanel.markDirty()
                                            }
                                        }
                                    }
                                }
                                Row {
                                    width: parent.width
                                    spacing: 8
                                    GlassTextField {
                                        id: aiKeyField
                                        width: parent.width - 132
                                        theme: root.theme
                                        password: true
                                        reveal: settingsPanel.aiRevealKey
                                        placeholder: settingsPanel.aiHasKey
                                                     ? tr("已保存，留空保持不变")
                                                     : tr("请输入 API Key")
                                        onEdited: {
                                            settingsPanel.aiKeyDraft = text.trim()
                                            if (text.trim() !== "") settingsPanel.aiClearKey = false
                                            settingsPanel.markDirty()
                                        }
                                    }
                                    LiquidGlassButton {
                                        width: 58
                                        height: 38
                                        labelSize: 11
                                        label: settingsPanel.aiRevealKey ? tr("隐藏") : tr("显示")
                                        theme: root.theme
                                        onClicked: settingsPanel.aiRevealKey = !settingsPanel.aiRevealKey
                                    }
                                    LiquidGlassButton {
                                        width: 58
                                        height: 38
                                        labelSize: 11
                                        label: tr("清除")
                                        theme: root.theme
                                        danger: true
                                        enabled: settingsPanel.aiHasKey && !settingsPanel.aiClearKey
                                        onClicked: {
                                            settingsPanel.aiKeyDraft = ""
                                            aiKeyField.text = ""
                                            settingsPanel.aiClearKey = true
                                            settingsPanel.aiRevealKey = false
                                            settingsPanel.markDirty()
                                        }
                                    }
                                }
                            }

                            // 高级参数
                            Row {
                                width: parent.width
                                spacing: 12
                                Column {
                                    width: (parent.width - 12) / 2
                                    spacing: 6
                                    Text { text: tr("温度（0–2，越低越稳定）"); font.pixelSize: 11; color: root.tSub1 }
                                    GlassTextField {
                                        id: aiTempField
                                        width: parent.width
                                        theme: root.theme
                                        placeholder: "0.4"
                                        validator: DoubleValidator { bottom: 0; top: 2; decimals: 2 }
                                        text: String(settingsPanel.aiTempDraft)
                                        onEdited: {
                                            var v = parseFloat(text)
                                            if (!isNaN(v)) {
                                                settingsPanel.aiTempDraft = Math.max(0, Math.min(2, v))
                                                settingsPanel.markDirty()
                                            }
                                        }
                                    }
                                }
                                Column {
                                    width: (parent.width - 12) / 2
                                    spacing: 6
                                    Text { text: tr("最大回复长度（tokens）"); font.pixelSize: 11; color: root.tSub1 }
                                    GlassTextField {
                                        id: aiMaxTokensField
                                        width: parent.width
                                        theme: root.theme
                                        placeholder: "600"
                                        validator: IntValidator { bottom: 64; top: 4096 }
                                        text: String(settingsPanel.aiMaxTokensDraft)
                                        onEdited: {
                                            var v = parseInt(text)
                                            if (!isNaN(v)) {
                                                settingsPanel.aiMaxTokensDraft = Math.max(64, Math.min(4096, v))
                                                settingsPanel.markDirty()
                                            }
                                        }
                                    }
                                }
                            }

                            // 测试连接
                            Row {
                                width: parent.width
                                spacing: 12
                                LiquidGlassButton {
                                    width: 108
                                    height: 36
                                    labelSize: 12
                                    label: settingsPanel.aiTestBusy ? tr("正在测试…") : tr("测试连接")
                                    theme: root.theme
                                    busy: settingsPanel.aiTestBusy
                                    enabled: !settingsPanel.aiTestBusy
                                    onClicked: {
                                        settingsPanel.aiTestBusy = true
                                        settingsPanel.aiTestOk = false
                                        settingsPanel.aiTestMsg = ""
                                        var payload = {
                                            ai_base_url: aiBaseField.text,
                                            ai_port: parseInt(aiPortField.text) || 443,
                                            ai_model: aiModelField.text,
                                            ai_api_key: aiKeyField.text,
                                            ai_clear_key: settingsPanel.aiClearKey,
                                            ai_timeout_sec: parseInt(aiTimeoutField.text) || 60
                                        }
                                        try {
                                            if (!backend.testAiConnection(JSON.stringify(payload))) {
                                                settingsPanel.aiTestBusy = false
                                                if (settingsPanel.aiTestMsg === "")
                                                    settingsPanel.aiTestMsg = tr("测试未开始，请检查填写内容")
                                            }
                                        } catch (e) {
                                            settingsPanel.aiTestBusy = false
                                            settingsPanel.aiTestMsg = tr("测试失败：") + e
                                        }
                                    }
                                }
                                Text {
                                    width: parent.width - 120
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: settingsPanel.aiTestMsg
                                    visible: text !== ""
                                    wrapMode: Text.WordWrap
                                    font.pixelSize: 11
                                    color: settingsPanel.aiTestOk ? "#34D399" : "#F87171"
                                }
                            }

                            Text {
                                width: parent.width
                                text: tr("测试连接会真实发送一次极小请求，验证地址、端口、模型和密钥；不会发送天气数据。")
                                wrapMode: Text.WordWrap
                                font.pixelSize: 10
                                color: root.tSub4
                            }

                            Item { width: 1; height: 4 }
                        }

                        // ---------- 关于 ----------
                        Column {
                            id: aboutBody
                            visible: settingsPanel.page === "about"
                            x: 24
                            y: 16
                            width: settingsFlick.width - 48
                            spacing: 16

                            Text {
                                text: tr("关于")
                                font.pixelSize: 22
                                font.weight: Font.DemiBold
                                color: root.tMain
                            }

                            Rectangle {
                                width: parent.width
                                radius: 16
                                color: root.light ? "#3DFFFFFF" : "#14FFFFFF"
                                border.width: 1
                                border.color: root.tChromeBd
                                height: aboutText.height + 32
                                Column {
                                    id: aboutText
                                    objectName: "aboutText"
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.top: parent.top
                                    anchors.topMargin: 16
                                    anchors.margins: 16
                                    spacing: 10
                                    Text {
                                        text: tr("软件介绍")
                                        font.pixelSize: 13
                                        font.weight: Font.DemiBold
                                        color: root.tMain
                                    }
                                    Text {
                                        text: tr("天气是一款桌面端天气应用，以 PySide6 + QML 构建界面，将多个公开气象数据源的结果并行获取后加权融合，输出温度、体感、降水相态、空气质量与 15 日预报，并在界面背景中呈现与当前天气、光照时段一致的实景画面。")
                                        width: parent.width
                                        wrapMode: Text.WordWrap
                                        lineHeight: 1.5
                                        font.pixelSize: 12
                                        color: root.tSub1
                                    }
                                }
                            }

                            Rectangle {
                                width: parent.width
                                radius: 16
                                color: root.light ? "#3DFFFFFF" : "#14FFFFFF"
                                border.width: 1
                                border.color: root.tChromeBd
                                height: 78
                                Column {
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.margins: 14
                                    spacing: 8
                                    Text {
                                        text: tr("天气 v13 · 数据来自 Open-Meteo / 中国天气网 / 中央气象台")
                                        font.pixelSize: 12
                                        color: root.tMain
                                        width: parent.width
                                        wrapMode: Text.WordWrap
                                    }
                                    Text {
                                        text: tr("预警：蓝黄橙红四级 · 每 30 分钟更新")
                                        font.pixelSize: 11
                                        color: root.tSub3
                                    }
                                }
                            }

                            // ---------- 反馈 ----------
                            Rectangle {
                                width: parent.width
                                radius: 16
                                color: root.light ? "#3DFFFFFF" : "#14FFFFFF"
                                border.width: 1
                                border.color: root.tChromeBd
                                height: fbCol.implicitHeight + 32

                                Column {
                                    id: fbCol
                                    objectName: "fbCol"
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.top: parent.top
                                    anchors.topMargin: 16
                                    anchors.margins: 16
                                    spacing: 10

                                    Text {
                                        text: tr("反馈")
                                        font.pixelSize: 13
                                        font.weight: Font.DemiBold
                                        color: root.tMain
                                    }

                                    Text {
                                        width: parent.width
                                        text: tr("遇到的问题、想要的功能，都可以写在这里，发送后直达开发者邮箱。")
                                        wrapMode: Text.WordWrap
                                        font.pixelSize: 11
                                        color: root.tSub3
                                    }

                                    Rectangle {
                                        width: parent.width
                                        height: 96
                                        radius: 12
                                        color: root.light ? "#40FFFFFF" : "#16FFFFFF"
                                        border.width: 1
                                        border.color: fbInput.activeFocus
                                                      ? (root.light ? "#B31E6FD9" : "#B37DD3FC")
                                                      : (root.light ? "#4D1C2B4A" : "#2EFFFFFF")
                                        Behavior on border.color { ColorAnimation { duration: 140 } }

                                        TextEdit {
                                            id: fbInput
                                            anchors.fill: parent
                                            anchors.margins: 11
                                            color: root.tMain
                                            font.pixelSize: 12
                                            wrapMode: TextEdit.Wrap
                                            selectByMouse: true
                                            clip: true
                                            Text {
                                                visible: fbInput.text.length === 0
                                                text: tr("例如：点开月相栏时，希望能直接看到未来 24 小时的数据")
                                                color: root.tSub4
                                                font.pixelSize: 12
                                            }
                                        }

                                        // 右键菜单（只认右键）
                                        MouseArea {
                                            anchors.fill: parent
                                            acceptedButtons: Qt.RightButton
                                            onPressed: function (mouse) {
                                                fbInput.forceActiveFocus()
                                                var p = mapToItem(null, mouse.x, mouse.y)
                                                root.showTextMenu(fbInput, p.x, p.y)
                                            }
                                        }
                                    }

                                    GlassTextField {
                                        id: fbContact
                                        width: parent.width
                                        theme: root.theme
                                        placeholder: tr("联系方式（可选，方便回复你）")
                                    }

                                    Row {
                                        width: parent.width
                                        spacing: 12

                                        LiquidGlassButton {
                                            width: 108
                                            height: 34
                                            labelSize: 12
                                            label: root.fbBusy ? tr("发送中…") : tr("发送反馈")
                                            theme: root.theme
                                            busy: root.fbBusy
                                            enabled: !root.fbBusy
                                            onClicked: {
                                                if (fbInput.text.replace(/\s/g, "").length < 4) {
                                                    root.fbOk = false
                                                    root.fbMsg = tr("内容太短，写两句再发")
                                                    return
                                                }
                                                root.fbMsg = ""
                                                root.fbOk = false
                                                if (!backend.sendFeedback("反馈", fbInput.text, fbContact.text))
                                                    root.fbBusy = false
                                            }
                                        }

                                        Text {
                                            width: Math.max(0, parent.width - 120)
                                            height: 34
                                            verticalAlignment: Text.AlignVCenter
                                            visible: text !== ""
                                            text: root.fbMsg
                                            wrapMode: Text.WordWrap
                                            font.pixelSize: 11
                                            color: root.fbOk ? "#34D399" : "#F87171"
                                        }
                                    }

                                    Column {
                                        width: parent.width
                                        visible: !root.fbReady
                                        spacing: 8

                                        Text {
                                            width: parent.width
                                            text: tr("首次使用要启用通道：到 web3forms.com 填一次邮箱，把收到的 access key 粘到这里。key 只存在本机 config.json，不会公开。")
                                            wrapMode: Text.WordWrap
                                            font.pixelSize: 10
                                            color: root.tSub4
                                        }

                                        Row {
                                            width: parent.width
                                            spacing: 10

                                            GlassTextField {
                                                id: fbKeyField
                                                width: Math.max(0, parent.width - 108)
                                                theme: root.theme
                                                placeholder: "access key"
                                            }

                                            LiquidGlassButton {
                                                width: 98
                                                height: 38
                                                labelSize: 12
                                                label: tr("启用")
                                                theme: root.theme
                                                onClicked: {
                                                    if (backend.saveFeedbackKey(fbKeyField.text)) {
                                                        root.fbReady = backend.feedbackReady()
                                                        root.fbOk = root.fbReady
                                                        root.fbMsg = root.fbReady
                                                                ? tr("通道已启用")
                                                                : tr("key 看起来不对，检查是否复制完整")
                                                        fbKeyField.text = ""
                                                    }
                                                }
                                            }
                                        }
                                    }

                                    Text {
                                        width: parent.width
                                        visible: root.fbReady
                                        text: tr("发送后直达 jiuweisangshenzxy2025@outlook.com")
                                        font.pixelSize: 10
                                        color: root.tSub4
                                    }
                                }
                            }

                            Text {
                                text: tr("液态玻璃界面：整窗共享光源、边缘折射、无级折射强度与实时预览。")
                                width: parent.width
                                wrapMode: Text.WordWrap
                                font.pixelSize: 11
                                color: root.tSub4
                            }

                            Item { width: 1; height: 6 }
                        }
                    }
                }
            }
        }

        SequentialAnimation {
            id: fadeIn
            PropertyAction { target: settingsPanel; property: "visible"; value: true }
            NumberAnimation { target: settingsPanel; property: "opacity"; to: 1; duration: 220; easing.type: Easing.OutCubic }
            PropertyAction { target: panelScale; property: "xScale"; value: 1 }
            PropertyAction { target: panelScale; property: "yScale"; value: 1 }
        }
        SequentialAnimation {
            id: fadeOut
            NumberAnimation { target: settingsPanel; property: "opacity"; to: 0; duration: 180; easing.type: Easing.InCubic }
            PropertyAction { target: settingsPanel; property: "visible"; value: false }
        }
        Timer {
            id: savedTimer
            interval: 2400
            repeat: false
            onTriggered: settingsPanel.savedFlash = false
        }
    }

    // ================= 刷新时的窗口边缘跑马灯（Siri 式光环） =================
    // 只有手动点刷新才点亮：一层 ShaderEffect 沿窗口圆角边缘画光带，
    // 一块高斯光斑绕着窗口跑一周（2.7s），加载结束后 intensity 淡回 0，
    // 定时器随即停止——不刷新时这一层完全不可见、不耗 GPU。
    ShaderEffect {
        id: edgeGlow
        anchors.fill: parent
        z: 980
        visible: root.edgeGlowIntensity > 0.003
        property real time: 0
        property real intensity: root.edgeGlowIntensity
        property vector2d size: Qt.vector2d(width, height)
        property real radius: root.maximized ? 0 : 26
        property color tint: "#8FD4FF"
        // 手点刷新：以刷新按钮为圆心先扩散一道波把整屏扫一遍（ripple 0→1），
        // 扫完这一层自动消失，边缘跑马灯接着绕圈转。
        property vector2d origin: Qt.vector2d(width - 60, 40)
        property real ripple: 1.0
        fragmentShader: "edge_glow.frag.qsb"

        Timer {
            interval: 16
            repeat: true
            running: root.edgeGlowIntensity > 0.003
            onTriggered: edgeGlow.time = (edgeGlow.time + 0.0058) % 1.0
        }
    }

    Connections {
        target: root
        function onLoadingChanged() {
            // 自动刷新（10 分钟一次）也要点亮，不能只有手点刷新才有光
            if (root.loading) {
                if (root.edgeGlowIntensity < 0.6)
                    root.edgeGlowIntensity = 1.0
            } else if (root.edgeGlowIntensity > 0) {
                root.edgeGlowIntensity = 0
            }
        }
    }

    // 扩散波：0→1 一次约 780ms，结束后 ripple=1 时 shader 直接跳过这一层
    NumberAnimation {
        id: glowRippleAnim
        target: edgeGlow
        property: "ripple"
        from: 0
        to: 1
        duration: 780
        easing.type: Easing.OutQuad
    }

    // 手点刷新按钮：点亮总强度 + 从按钮中心开一波扩散
    function triggerRefreshGlow(src) {
        root.edgeGlowIntensity = 1.0
        if (src) {
            try {
                var p = src.mapToItem(root.contentItem, src.width / 2, src.height / 2)
                edgeGlow.origin = Qt.vector2d(p.x, p.y)
            } catch (e) {}
        }
        glowRippleAnim.stop()
        edgeGlow.ripple = 0
        glowRippleAnim.start()
    }

    // ================= 桌面小组件（独立置顶小窗：悬停展开、移开收起） =================
    // 用 createObject(null) 单独创建、parent 传 null：如果直接写在主窗里面，
    // 它会变成主窗的 owned window，主窗一最小化/收托盘，系统就把小组件一起藏了。
    property var widgetWin: null

    Component {
        id: widgetComp
        DesktopWidget {
            tempUnit: root.tempUnit
            wx: root.wd
            enable: root.widgetEnabled
            // 只有「关闭后收到托盘」模式下，单击小组件才唤起主界面
            trayMode: root.closeAction === "tray"
            initPos: {
                try {
                    return JSON.parse((typeof initialWidgetPos !== "undefined" && initialWidgetPos)
                                      ? initialWidgetPos : "[]")
                } catch (e) {
                    return []
                }
            }
            onOpenRequested: root.showFromTray()
        }
    }

    // ================= 托盘右键菜单 =================
    // QGuiApplication 下用不了 QWidget 的 QMenu，所以这里自绘一个小窗：
    // 无边框、置顶、Tool，跟随主题配色，点击外部或按 Esc 关闭。
    property var trayMenuWin: null

    // 托盘右键：main.py 发信号过来（QMetaObject.invokeMethod 调不到 QML 函数，只能走信号）
    Connections {
        target: backend
        function onTrayMenuRequested(px, py) { root.showTrayMenu(px, py) }
    }

    function showTrayMenu(px, py) {
        if (!root.trayMenuWin)
            return
        root.trayMenuWin.popupAt(px, py)
    }

    Component {
        id: trayMenuComp
        Window {
            id: tm
            width: 188
            height: menuCol.implicitHeight + 22
            color: "transparent"
            flags: Qt.Popup | Qt.WindowStaysOnTopHint | Qt.NoDropShadowWindowHint
            visible: false

            property var keys: ["show", "widget", "settings", "gap", "quit"]

            function popupAt(px, py) {
                var sw = 1920
                var sh = 1080
                try { sw = Screen.width; sh = Screen.height } catch (e) {}
                var w = tm.width
                var h = tm.height
                // 默认弹在鼠标左上方（托盘一般在右下角），越界时翻到另一侧
                var x = px - w + 6
                var y = py - h - 6
                if (x < 6) x = 6
                if (x + w > sw - 6) x = sw - w - 6
                if (y < 6) y = py + 10
                if (y + h > sh - 6) y = sh - h - 6
                tm.x = Math.round(x)
                tm.y = Math.round(y)
                // Qt.Popup：由 Qt 自己抓鼠标，点外面/按 Esc 自动关闭，
                // 不依赖窗口是否抢到前台激活权（后台进程抢不到，原来的方案就是死在这）
                tm.visible = true
            }

            function labelFor(k) {
                if (k === "show") return root.tr("显示主界面")
                if (k === "widget") return root.widgetEnabled ? root.tr("关闭桌面小组件") : root.tr("开启桌面小组件")
                if (k === "settings") return root.tr("设置")
                if (k === "quit") return root.tr("退出天气")
                return ""
            }

            function activate(k) {
                tm.visible = false
                if (k === "show") {
                    root.showFromTray()
                } else if (k === "widget") {
                    try { backend.setWidgetEnabled(!root.widgetEnabled) } catch (e) {}
                } else if (k === "settings") {
                    root.showFromTray()
                    settingsPanel.open()
                } else if (k === "quit") {
                    root.bypassClose = true
                    try { backend.quitApp() } catch (e2) { Qt.quit() }
                }
            }

            onVisibleChanged: {
                if (visible) {
                    root.touchGlass()
                    tm.openedRecently = true
                    armTimer.restart()
                }
            }
            // 点菜单外面自动收起：本进程没激活时 Qt.Popup 收不到外面的点击，
            // 所以自己轮询鼠标键，按下的位置不在菜单上就关。
            MouseArea {
                id: hoverGuard
                anchors.fill: parent
                hoverEnabled: true
                acceptedButtons: Qt.NoButton
            }

            Timer {
                id: outsideTimer
                interval: 60
                repeat: true
                running: tm.visible && !tm.openedRecently
                onTriggered: {
                    if (!backend.mouseButtonDown())
                        return
                    if (!hoverGuard.containsMouse)
                        tm.visible = false
                }
            }

            // 刚弹出的 200ms 内不判定（右键本身就是"按下"状态）
            property bool openedRecently: false
            Timer {
                id: armTimer
                interval: 200
                onTriggered: tm.openedRecently = false
            }

            // 投影：两层柔化矩形，替代 QWidget 菜单的系统阴影
            Rectangle {
                anchors.fill: card
                anchors.margins: -4
                radius: 18
                color: "#0A0F1E"
                opacity: 0.22
            }

            Rectangle {
                id: card
                anchors.fill: parent
                anchors.margins: 4
                radius: 13
                color: root.light ? "#F7FFFFFF" : "#F2162236"
                border.width: 1
                border.color: root.light ? "#331C2B4A" : "#24FFFFFF"
            }

            Column {
                id: menuCol
                x: 8
                y: 11
                width: tm.width - 16
                spacing: 2

                Repeater {
                    model: tm.keys
                    Item {
                        width: menuCol.width
                        height: (modelData === "gap") ? 9 : 30

                        Rectangle {
                            visible: modelData === "gap"
                            x: 4
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width - 8
                            height: 1
                            color: root.light ? "#1F1C2B4A" : "#1FFFFFFF"
                        }

                        Rectangle {
                            anchors.fill: parent
                            visible: modelData !== "gap"
                            radius: 8
                            color: (modelData === "quit") ? "#E5484D" : (root.light ? "#141C2B4A" : "#1AFFFFFF")
                            opacity: (hoverArea.containsMouse && modelData !== "gap") ? 1.0 : 0.0
                            Behavior on opacity { NumberAnimation { duration: 110; easing.type: Easing.OutCubic } }
                        }

                        Text {
                            visible: modelData !== "gap"
                            anchors.left: parent.left
                            anchors.leftMargin: 10
                            anchors.verticalCenter: parent.verticalCenter
                            text: tm.labelFor(modelData)
                            font.pixelSize: 12
                            color: (modelData === "quit")
                                   ? ((hoverArea.containsMouse) ? "#FFFFFF" : "#E5484D")
                                   : (root.light ? "#1C2B4A" : "#FFFFFF")
                        }

                        MouseArea {
                            id: hoverArea
                            anchors.fill: parent
                            hoverEnabled: true
                            enabled: modelData !== "gap"
                            cursorShape: Qt.PointingHandCursor
                            onClicked: tm.activate(modelData)
                        }
                    }
                }
            }
        }
    }

    // 从托盘恢复后补一次原生窗口样式（最大化/任务栏行为）
    Timer {
        id: restoreFix
        interval: 30
        repeat: false
        onTriggered: {
            try { backend.report("restore") } catch (e) {}
        }
    }

    // ================= 首次关闭询问：锁住界面，二选一之后才真正关闭 =================
    Item {
        id: closeAsk
        anchors.fill: parent
        z: 1200
        visible: root.closeAskOpen
        opacity: root.closeAskOpen ? 1 : 0
        Behavior on opacity { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

        Rectangle {
            anchors.fill: parent
            color: root.light ? "#5C0F1828" : "#99070C14"

            // 吃掉所有点击与滚轮：询问期间界面处于锁定状态
            MouseArea {
                anchors.fill: parent
                hoverEnabled: true
                acceptedButtons: Qt.AllButtons
                onWheel: function (w) { w.accepted = true }
                onClicked: {}
            }
        }

        Rectangle {
            id: closeCard
            width: 432
            height: 226
            anchors.centerIn: parent
            radius: 22
            color: root.light ? "#F7FFFFFF" : "#F2262C38"
            border.width: 1
            border.color: root.light ? "#CCFFFFFF" : "#2EFFFFFF"

            SequentialAnimation {
                running: root.closeAskOpen
                PropertyAction { target: closeCard; property: "scale"; value: 0.94 }
                ParallelAnimation {
                    NumberAnimation { target: closeCard; property: "scale"; to: 1; duration: 200; easing.type: Easing.OutCubic }
                }
            }

            Column {
                anchors.fill: parent
                anchors.margins: 24
                spacing: 8

                Text {
                    text: tr("要关闭天气吗？")
                    font.pixelSize: 18
                    font.weight: Font.DemiBold
                    color: root.tMain
                }
                Text {
                    width: parent.width
                    text: tr("关闭方式只问这一次，之后可以在设置里随时改。")
                    font.pixelSize: 12
                    color: root.tSub2
                    wrapMode: Text.WordWrap
                }

                Item { width: 1; height: 10 }

                Row {
                    spacing: 12

                    // 收到托盘
                    Column {
                        width: 186
                        spacing: 6
                        Rectangle {
                            width: parent.width
                            height: 44
                            radius: 22
                            color: trayOpt.containsMouse ? "#2F6FE0" : "#2D6FE8"
                            Behavior on color { ColorAnimation { duration: 140 } }
                            Rectangle {
                                anchors.fill: parent
                                anchors.margins: 1
                                radius: 21
                                color: "transparent"
                                border.width: 1
                                border.color: "#66FFFFFF"
                            }
                            Row {
                                anchors.centerIn: parent
                                spacing: 7
                                Text {
                                    text: "⤓"
                                    font.pixelSize: 15
                                    color: "#FFFFFF"
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                                Text {
                                    text: tr("收到托盘")
                                    font.pixelSize: 13
                                    font.weight: Font.DemiBold
                                    color: "#FFFFFF"
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                            }
                            MouseArea {
                                id: trayOpt
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.chooseCloseAction("tray")
                            }
                        }
                        Text {
                            width: parent.width
                            text: tr("后台继续刷新，托盘图标可随时唤回")
                            font.pixelSize: 10
                            color: root.tSub4
                            wrapMode: Text.WordWrap
                        }
                    }

                    // 完全退出
                    Column {
                        width: 186
                        spacing: 6
                        Rectangle {
                            width: parent.width
                            height: 44
                            radius: 22
                            color: quitOpt.containsMouse ? (root.light ? "#141C2B4A" : "#26FFFFFF")
                                                         : (root.light ? "#0F1C2B4A" : "#1AFFFFFF")
                            border.width: 1
                            border.color: root.tChromeBd
                            Behavior on color { ColorAnimation { duration: 140 } }
                            Text {
                                anchors.centerIn: parent
                                text: tr("完全退出")
                                font.pixelSize: 13
                                font.weight: Font.DemiBold
                                color: root.tMain
                            }
                            MouseArea {
                                id: quitOpt
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.chooseCloseAction("quit")
                            }
                        }
                        Text {
                            width: parent.width
                            text: tr("停止刷新，桌面小组件一起消失")
                            font.pixelSize: 10
                            color: root.tSub4
                            wrapMode: Text.WordWrap
                        }
                    }
                }
            }
        }
    }
}
