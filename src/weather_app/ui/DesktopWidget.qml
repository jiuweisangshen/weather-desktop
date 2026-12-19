import QtQuick 2.15
import QtQuick.Window 2.15

// 桌面小组件：置顶、无边框、透明背景。
// 外观照 WinWidget 的浅色磨砂圆角卡做，不跟随应用深色主题。
//
// 关键结构（决定了动画丝不丝滑）：
//   窗口尺寸固定为展开后的大小（384×210 + 12 边距），卡片本身在窗口里做 width/height 动画。
//   早先是动窗口尺寸，Windows 每帧真去 SetWindowPos 改窗口矩形，必掉帧；
//   现在窗口不动、只有卡片重绘，260ms 的 OutQuart 才是一段连续的弧线。
//
// 交互（悬停展开 / 移开收起 / 单击唤起 / 按住拖动 / 贴边吸附）全部走
// 90ms 一次的全局光标轮询，不依赖窗口事件：这个窗口是 Qt.WindowTransparentForInput
// 的点击穿透窗口（否则收起态那圈透明边距会挡住下层窗口的点击），
// 而 Windows 上置顶 Tool 窗口本来就收不到 hover。
Window {
    id: dw

    property string tempUnit: "C"
    // 注意：不能叫 data —— Window 的默认属性就是 data，会被覆盖导致子项挂不进窗口
    property var wx: ({})
    // 设置里的开关：关掉就整块隐藏
    property bool enable: true
    // 只有在「关闭后收到托盘」模式下，单击才允许唤起主界面
    property bool trayMode: false
    property var initPos: []
    signal openRequested()

    // 固定浅色（照 WinWidget）
    readonly property bool lt: true
    readonly property var cur: (wx && wx.current) ? wx.current : ({})
    readonly property var today: (wx && wx.today) ? wx.today : ({})
    readonly property var loc: (wx && wx.location) ? wx.location : ({})
    readonly property var meta: (wx && wx.meta) ? wx.meta : ({})

    readonly property int pad: 12
    readonly property int slimW: 176
    readonly property int slimH: 56
    readonly property int wideW: 360
    readonly property int wideH: 186

    // 卡片尺寸（动画对象）——窗口始终是展开尺寸
    property int cardW: expanded ? wideW : slimW
    property int cardH: expanded ? wideH : slimH
    property real cardRadius: expanded ? 22 : 28

    property bool expanded: false
    property real hx: cardW * 0.5   // 鼠标位置（卡片坐标），驱动高光
    property real hy: cardH * 0.5
    property bool hovered: false
    // 鼠标光斑强度：与主应用一样做缓动，避免进出瞬间硬跳
    property real hoverLevel: hovered ? 1 : 0
    Behavior on hoverLevel { NumberAnimation { duration: 360; easing.type: Easing.OutCubic } }

    // 展开/收起：卡片尺寸 + 圆角一起走，同一条曲线，避免"先变宽再变圆"的分段感
    Behavior on cardW { NumberAnimation { duration: 260; easing.type: Easing.OutQuart } }
    Behavior on cardH { NumberAnimation { duration: 260; easing.type: Easing.OutQuart } }
    Behavior on cardRadius { NumberAnimation { duration: 260; easing.type: Easing.OutQuart } }

    function conv(v) {
        if (v === null || v === undefined || v === "")
            return null
        var n = parseFloat(v)
        if (isNaN(n))
            return null
        return dw.tempUnit === "F" ? n * 9 / 5 + 32 : n
    }
    function fmt(v, dec) {
        var n = dw.conv(v)
        if (n === null)
            return "--"
        var d = (dec === undefined) ? 0 : dec
        var s = n.toFixed(d)
        if (s.indexOf(".") >= 0)
            s = s.replace(/0+$/, "").replace(/\.$/, "")
        return s
    }
    function t(s) {
        try { return qstr.tr(s) } catch (e) { return s }
    }
    function iconKey() {
        var k = dw.cur ? dw.cur.icon : ""
        return (k && k !== "") ? k : "cloudy"
    }

    // ---- 窗口几何：窗口永远"正好裹住卡片"，只比卡片大一圈 pad ----
    // 为什么不把窗口固定成 384×210：那样收起态窗口里有一大片透明区，
    // 会挡住下层窗口的点击（system region 裁切在这台机器上不生效，已验证）。
    // 为什么不各自分别写 x 和 width：Qt 会分成两次 SetWindowPos，
    // 中间那一帧是"新宽度 + 旧位置"，看起来就是卡片横跳一下。
    // 现在改成每帧算好 4 个数，一次 setGeometry 交给 Windows（单个 SetWindowPos），
    // 卡片贴在窗口左上那份 pad 上，尺寸变化时窗口跟着长，视觉上只有卡片自己在长大。
    width: slimW + pad * 2
    height: slimH + pad * 2

    // 卡片在屏幕上的位置：anchorRight 时记卡片右边缘，否则记左边缘
    property real edgeX: 0
    property real cardTop: 0
    // true = 卡片贴屏幕右边常驻，向左展开；false = 贴左边
    property bool anchorRight: true
    function cardLeft() { return dw.anchorRight ? (dw.edgeX - dw.cardW) : dw.edgeX }

    // 每帧把卡片外框算成窗口矩形，一次性下发给窗口
    function syncGeom() {
        if (!dw.positioned)
            return
        var cw = Math.round(dw.cardW)
        var ch = Math.round(dw.cardH)
        var l = Math.round(dw.cardLeft()) - dw.pad
        var t = Math.round(dw.cardTop) - dw.pad
        try { backend.widgetGeom(l, t, cw + dw.pad * 2, ch + dw.pad * 2) } catch (e) {
            dw.x = l
            dw.y = t
            dw.width = cw + dw.pad * 2
            dw.height = ch + dw.pad * 2
        }
    }
    // 位置算好之前不显示，避免在 (0,0) 闪一下
    property bool positioned: false
    visible: enable && positioned
    color: "transparent"
    title: "天气小组件"
    // 不再用 WindowTransparentForInput：点击穿透会让按下事件落到下面的窗口上，
    // 如果底下正好是标题栏，系统会进入"拖窗口"的模态循环，Qt 事件循环被卡住，
    // 小组件就表现为"按下去纹丝不动"。现在正常收鼠标，拖动走 MouseArea。
    // WindowDoesNotAcceptFocus：拖它/点它不抢走你正在用的窗口的焦点。
    flags: Qt.FramelessWindowHint | Qt.WindowStaysOnTopHint | Qt.Tool
           | Qt.NoDropShadowWindowHint | Qt.WindowDoesNotAcceptFocus

    // 展开/收起：只改卡片的宽高，窗口由 syncGeom 每帧跟上
    function expandNow() {
        if (dw.expanded)
            return
        dw.expanded = true
    }
    function collapseNow() {
        if (!dw.expanded)
            return
        dw.expanded = false
    }

    // ---------- 首次定位：记住的位置，否则主屏右上角 ----------
    function defaultEdgeX() {
        var sw = 1920
        try { sw = Screen.width } catch (e) {}
        return sw - 4
    }

    function placeFirstTime() {
        // 存下来的是"收起态卡片"左边缘的 x + 上边缘 y
        var ok = false
        try {
            if (initPos && initPos.length === 2) {
                var sw0 = 1536
                try { sw0 = Screen.width } catch (e0) {}
                var cx = initPos[0] + dw.pad
                dw.anchorRight = (cx + dw.slimW * 0.5) >= sw0 * 0.5
                dw.edgeX = dw.anchorRight ? (cx + dw.slimW) : cx
                dw.cardTop = initPos[1] + dw.pad
                ok = true
            }
        } catch (e) {}
        if (!ok) {
            dw.anchorRight = true
            dw.edgeX = dw.defaultEdgeX()
            dw.cardTop = 28 + dw.pad
        }
        dw.positioned = true
        dw.syncGeom()
    }
    Component.onCompleted: placeTimer.start()
    Timer { id: placeTimer; interval: 60; repeat: false; onTriggered: dw.placeFirstTime() }
    onCardWChanged: dw.syncGeom()
    onCardHChanged: dw.syncGeom()

    // ---------- 贴边吸附 ----------
    // 按卡片真实外框对齐屏幕边（窗口比卡片大一圈 pad，不能拿窗口矩形算）
    function cardRealW() { return dw.cardW }
    function cardRealH() { return dw.cardH }

    function snapToEdge() {
        var sw = 1920
        var sh = 1080
        try { sw = Screen.width; sh = Screen.height } catch (e) {}
        var m = 24
        var cw = dw.cardRealW()
        var ch = dw.cardRealH()
        var cardL = dw.cardLeft()
        var cardT = dw.cardTop
        if (dw.anchorRight) {
            if (dw.edgeX > sw - m)
                dw.edgeX = sw
        } else {
            if (dw.edgeX < m)
                dw.edgeX = 0
        }
        if (cardL > sw - cw + 2)
            dw.edgeX = dw.anchorRight ? sw : (sw - cw)
        if (cardT < m)
            dw.cardTop = 0
        else if (cardT + ch > sh)
            dw.cardTop = sh - ch
        dw.syncGeom()
    }

    // 卡片靠哪一侧：右半屏向右展开（默认），左半屏向左展开。
    // 翻转时保持卡片在屏幕上的位置不变，只换"记的是哪条边"。
    function updateAnchor() {
        var sw = 1920
        try { sw = Screen.width } catch (e) {}
        var wantRight = (dw.cardLeft() + dw.cardW * 0.5) >= sw * 0.5
        if (wantRight === dw.anchorRight)
            return
        var l = dw.cardLeft()
        dw.anchorRight = wantRight
        dw.edgeX = wantRight ? (l + dw.cardW) : l
        dw.syncGeom()
    }

    // ---------- 投影 ----------
    Repeater {
        model: 3
        Rectangle {
            x: card.x - (index + 1) * 3
            y: card.y - (index + 1) * 3
            width: card.width + (index + 1) * 6
            height: card.height + (index + 1) * 6
            radius: card.radius + (index + 1) * 3
            color: "#1B2740"
            opacity: 0.09 - index * 0.026
            z: -1
        }
    }

    // ---------- 卡片 ----------
    Rectangle {
        id: card
        // 窗口正好裹住卡片，卡片永远贴在左上那一圈 pad 上
        x: dw.pad
        y: dw.pad
        width: dw.cardW
        height: dw.cardH
        radius: dw.cardRadius
        clip: true
        // 着色器没就绪时的兜底白底
        color: "#FFFFFFFF"

        // 直接复用主应用玻璃卡那一套光照：边缘切面 + 1px 镜面线 + 鼠标跟随光斑
        ShaderEffect {
            id: glass
            anchors.fill: parent
            fragmentShader: "widget.frag.qsb"
            property vector2d cardSize: Qt.vector2d(width, height)
            property real radius: card.radius
            property real hover: dw.hoverLevel
            property vector2d mouseLocal: Qt.vector2d(dw.hx, dw.hy)
            property vector2d sunDir: Qt.vector2d(-0.6, -0.8)
            property real lightBlend: 1.0
        }

        // ================= 收起态 =================
        Item {
            id: slim
            anchors.fill: parent
            z: 1
            opacity: dw.expanded ? 0 : 1
            visible: opacity > 0.01
            Behavior on opacity { NumberAnimation { duration: 150 } }

            WeatherIcon {
                key: dw.iconKey()
                size: 26
                theme: "light"
                x: 18
                anchors.verticalCenter: parent.verticalCenter
            }
            Text {
                id: tempT
                text: dw.fmt(dw.cur.temp) + "°"
                font.pixelSize: 20
                font.weight: Font.DemiBold
                font.family: "Segoe UI"
                color: "#1B2740"
                anchors.left: parent.left
                anchors.leftMargin: 53
                anchors.verticalCenter: parent.verticalCenter
            }
            Text {
                text: dw.t("体感") + " " + dw.fmt(dw.cur.feels) + "°"
                font.pixelSize: 10
                color: "#8C1B2740"
                anchors.left: tempT.right
                anchors.leftMargin: 10
                anchors.verticalCenter: parent.verticalCenter
            }
        }

        // ================= 展开态 =================
        Column {
            id: wide
            anchors.fill: parent
            anchors.margins: 20
            spacing: 0
            z: 1
            opacity: dw.expanded ? 1 : 0
            visible: opacity > 0.01
            // 展开时内容稍晚一点起来，避免"字先冒出来、卡还没展开"
            Behavior on opacity { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }

            // 城市 + 描述 + 更新时间
            Item {
                width: parent.width
                height: 18
                Text {
                    id: cityT
                    text: dw.loc.name ? dw.loc.name : "--"
                    font.pixelSize: 13
                    font.weight: Font.DemiBold
                    color: "#1B2740"
                    anchors.verticalCenter: parent.verticalCenter
                }
                Text {
                    text: dw.cur.desc ? dw.cur.desc : ""
                    font.pixelSize: 11
                    color: "#8C1B2740"
                    anchors.left: cityT.right
                    anchors.leftMargin: 8
                    anchors.verticalCenter: parent.verticalCenter
                }
                Text {
                    text: dw.meta.updated ? dw.meta.updated : ""
                    font.pixelSize: 10
                    color: "#5C1B2740"
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            // 大温度 + 今日高低温
            Item {
                width: parent.width
                height: 62
                Text {
                    id: bigT
                    text: dw.fmt(dw.cur.temp)
                    font.pixelSize: 44
                    font.weight: Font.DemiBold
                    font.family: "Segoe UI"
                    color: "#1B2740"
                    y: 6
                }
                Text {
                    text: "°" + dw.tempUnit
                    font.pixelSize: 15
                    color: "#8C1B2740"
                    anchors.left: bigT.right
                    anchors.leftMargin: 2
                    anchors.baseline: bigT.baseline
                }
                Text {
                    text: dw.t("今日") + " " + dw.fmt(dw.today.tmax) + "° / " + dw.fmt(dw.today.tmin) + "°"
                    font.pixelSize: 11
                    color: "#8C1B2740"
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            // 体感
            Text {
                text: dw.t("体感") + " " + dw.fmt(dw.cur.feels, 1) + "°"
                font.pixelSize: 11
                color: "#991B2740"
                height: 16
            }

            // 分隔线
            Rectangle {
                width: parent.width
                height: 1
                color: "#1A1B2740"
            }

            // 三个小指标
            Item {
                width: parent.width
                height: 49
                Row {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.topMargin: 9
                    spacing: 0
                    Repeater {
                        model: [
                            { k: "湿度", v: (dw.cur.humidity !== null && dw.cur.humidity !== undefined) ? dw.cur.humidity + "%" : "--" },
                            { k: "风", v: (dw.cur.wind_kmh !== null && dw.cur.wind_kmh !== undefined) ? dw.fmt(dw.cur.wind_kmh, 1) + " km/h" : "--" },
                            { k: "降水", v: (dw.today.prob !== null && dw.today.prob !== undefined) ? dw.today.prob + "%" : "--" }
                        ]
                        Item {
                            width: (wide.width) / 3
                            height: 34
                            Text {
                                text: dw.t(modelData.k)
                                font.pixelSize: 10
                                color: "#731B2740"
                            }
                            Text {
                                y: 14
                                text: modelData.v
                                font.pixelSize: 13
                                font.weight: Font.DemiBold
                                color: "#1B2740"
                            }
                        }
                    }
                }
            }
        }
    }

    // ---------- 交互：真实鼠标事件 ----------
    // 早先用的是"点击穿透窗口 + 全局轮询 GetAsyncKeyState"，看起来能用，
    // 实际很脆：点击穿透意味着按下事件落到下面的窗口上，
    // 如果小组件正好压在别的窗口的标题栏（默认位置就在主窗右上角），
    // 系统会进入"拖动那个窗口"的模态循环，Qt 的事件循环整个卡住 ——
    // 表现就是按住小组件纹丝不动，松手还顺手把主窗从最大化拽了出来（"点它也算打开"）。
    // 现在窗口正常收鼠标：拖动、单击、悬停全部交给 MouseArea，不再轮询。
    property bool cursorInside: false
    property bool dragHold: false

    MouseArea {
        id: hit
        anchors.fill: card
        acceptedButtons: Qt.LeftButton
        hoverEnabled: true
        preventStealing: true
        cursorShape: Qt.PointingHandCursor

        property real pressGX: 0
        property real pressGY: 0
        property real winSX: 0
        property real winSY: 0
        property real baseL: 0
        property real baseR: 0
        property real baseT: 0
        property bool moved: false
        property bool dragging: false

        onEntered: {
            dw.cursorInside = true
            dw.hovered = true
            enterTimer.start()
        }
        onExited: {
            dw.cursorInside = false
            leaveTimer.start()
        }
        onPositionChanged: function (m) {
            // 鼠标跟随高光（卡片局部坐标）
            dw.hx = m.x
            dw.hy = m.y
            if (!pressed)
                return
            var g = hit.mapToGlobal(m.x, m.y)
            var dx = g.x - pressGX
            var dy = g.y - pressGY
            if (!moved && (Math.abs(dx) > 4 || Math.abs(dy) > 4))
                moved = true
            if (!dragging && (Math.abs(dx) > 8 || Math.abs(dy) > 8)) {
                dragging = true
                dw.dragHold = true
                leaveTimer.stop()
            }
            if (dragging) {
                dw.cardTop = baseT + dy
                dw.edgeX = dw.anchorRight ? (baseR + dx) : (baseL + dx)
                dw.syncGeom()
            }
        }
        onPressed: function (m) {
            if (m.button !== Qt.LeftButton)
                return
            var g = hit.mapToGlobal(m.x, m.y)
            pressGX = g.x
            pressGY = g.y
            winSX = dw.x
            winSY = dw.y
            baseL = dw.cardLeft()
            baseR = dw.edgeX
            baseT = dw.cardTop
            moved = false
            dragging = false
            enterTimer.stop()
        }
        onReleased: function (m) {
            if (dragging) {
                dw.updateAnchor()
                dw.snapToEdge()
                // 存"收起态卡片"左边缘对应的窗口 x，跟 placeFirstTime 的读法一致
                var saveX = Math.round((dw.anchorRight ? (dw.edgeX - dw.slimW) : dw.cardLeft()) - dw.pad)
                var saveY = Math.round(dw.cardTop - dw.pad)
                try { backend.widgetMoved(saveX, saveY) } catch (e3) {}
                dw.cursorInside = (m.x >= 0 && m.y >= 0 && m.x <= hit.width && m.y <= hit.height)
                dw.hovered = dw.cursorInside
                if (!dw.cursorInside)
                    leaveTimer.start()
            } else if (!moved && dw.trayMode) {
                // 只有"按下-松开都没挪窝"才算点一下；稍微拖一点不会再把主界面叫出来
                dw.openRequested()
            }
            dragging = false
            dw.dragHold = false
        }
        onCanceled: {
            dragging = false
            dw.dragHold = false
        }
    }

    // 进入稍等 120ms 再展开，避免鼠标划过时乱弹
    Timer {
        id: enterTimer
        interval: 120
        repeat: false
        onTriggered: {
            if (dw.cursorInside && !dw.dragHold) {
                dw.hovered = true
                dw.expandNow()
            }
        }
    }
    // 离开延迟 260ms 收起，避免在边缘抖动
    Timer {
        id: leaveTimer
        interval: 260
        repeat: false
        onTriggered: {
            if (!dw.cursorInside && !dw.dragHold) {
                dw.hovered = false
                dw.collapseNow()
            }
        }
    }
}
