import QtQuick 2.15

// 指标展开卡：点中某个指标磁贴后，该磁贴原地放大成一张全宽横向卡片，
// 展示未来 48 小时逐小时数据（24 小时那档已取消，只留 48 小时）。
//   · 打开：从被点磁贴的矩形放大到整行，320ms OutCubic
//   · 关闭：淡出 + 高度回落，磁贴区重新出现
GlassCard {
    id: card

    // theme 继承自 GlassCard
    property bool open: false
    property string title: ""
    property string unit: ""
    property string iconKey: ""
    property string value: ""
    property string sub: ""
    // metric = 普通指标；moon = 月亮高度角
    property string mode: "metric"
    property var series: []

    signal closed()
    signal closeRequested()

    readonly property bool lt: card.theme === "light"

    // series 在收起动画播完前仍由主界面保留；_last 仅作兜底，避免中途被清空
    property var _last: []
    onSeriesChanged: {
        if (series && series.length > 0)
            card._last = series
    }

    function t(s) {
        try { return backend.translate(s) } catch (e) { return s }
    }

    // 几何走 4 个普通属性 + Behavior，方便「先瞬间落到磁贴矩形，再动画铺满整块指标区」
    property real gx: 0
    property real gy: 0
    property real gw: 0
    property real gh: 300

    // 容器可用区域：放大后铺满整个指标区（8 磁贴 + 月相卡），下方卡片不位移
    readonly property real avail: parent ? parent.width : gw
    readonly property real availH: parent ? parent.height : 300
    property bool _shown: false
    property bool _closing: false
    // 被点磁贴的原始矩形（关闭时缩回这里）
    property real _sx: 0
    property real _sy: 0
    property real _sw: 0
    property real _sh: 0

    x: Math.max(0, Math.min(gx, avail - width))
    y: gy
    width: gw > avail ? avail : gw
    height: gh
    opacity: 1
    visible: _shown
    z: 20
    pad: 20
    radius: 24
    hoverable: false
    clip: true

    // 起始矩形（被点磁贴的位置），由 main.qml 在打开时传入
    property bool seedMode: false

    function seed(x0, y0, w0, h0) {
        closeTimer.stop()
        card._sx = x0
        card._sy = y0
        card._sw = w0
        card._sh = h0
        card._closing = false
        card.seedMode = true
        card.gx = x0
        card.gy = y0
        card.gw = w0
        card.gh = h0
        card._shown = true
        seedTimer.restart()
    }

    function expandTo(w, h) {
        card.gx = 0
        card.gy = 0
        card.gw = w
        card.gh = h
    }

    Component.onCompleted: {
        if (!card.seedMode && card.gw === 0)
            card.gw = card.parent ? card.parent.width : 0
    }

    // 打开：先停在磁贴矩形，下一帧再动画铺满整个指标区。
    // 关闭：缩回起始磁贴矩形，缩到位后才真正隐藏并通知主界面清空状态。
    onOpenChanged: {
        if (card.open) {
            closeTimer.stop()
            card._closing = false
            card._shown = true
            // seed() 已启动 seedTimer 时不要打断它；直接打开（无 seed）则立刻铺满
            if (!card.seedMode && card.gw < card.avail - 0.5) {
                seedTimer.stop()
                card.expandTo(card.avail, card.availH)
            }
        } else if (card._shown) {
            seedTimer.stop()
            card._closing = true
            card.seedMode = false
            card.gx = card._sx
            card.gy = card._sy
            card.gw = card._sw
            card.gh = card._sh
            closeTimer.restart()
        }
    }

    Timer {
        id: seedTimer
        interval: 30
        repeat: false
        onTriggered: {
            if (!card.open)
                return
            card.seedMode = false
            card.expandTo(card.avail, card.availH)
        }
    }

    Timer {
        id: closeTimer
        interval: 340
        repeat: false
        onTriggered: {
            card._closing = false
            card._shown = false
            card.closed()
        }
    }

    Behavior on gx { enabled: !card.seedMode; NumberAnimation { duration: 320; easing.type: Easing.OutCubic } }
    Behavior on gy { enabled: !card.seedMode; NumberAnimation { duration: 320; easing.type: Easing.OutCubic } }
    Behavior on gw { enabled: !card.seedMode; NumberAnimation { duration: 320; easing.type: Easing.OutCubic } }
    Behavior on gh { enabled: !card.seedMode; NumberAnimation { duration: 320; easing.type: Easing.OutCubic } }


    // 归一化范围（has=false 表示序列里没有有效数字）
    readonly property var range: {
        var lo = Infinity
        var hi = -Infinity
        for (var i = 0; i < (card._last ? card._last.length : 0); i++) {
            var v = card._last[i].v
            if (v === null || v === undefined || isNaN(v))
                continue
            if (v < lo) lo = v
            if (v > hi) hi = v
        }
        if (lo === Infinity) return { lo: 0, hi: 1, has: false, rawLo: 0, rawHi: 0 }
        var rawLo = lo
        var rawHi = hi
        if (hi - lo < 0.001) hi = lo + 1
        return { lo: lo, hi: hi, has: true, rawLo: rawLo, rawHi: rawHi }
    }

    // 内容随卡片展开淡入、随收起淡出；卡片本体不靠整体透明度显隐，避免收起时和底层磁贴叠影发闪
    Item {
        id: contentWrap
        anchors.fill: parent
        opacity: card.open ? 1 : 0
        enabled: card.open
        Behavior on opacity { NumberAnimation { duration: 170; easing.type: Easing.OutCubic } }

    Row {
        anchors.fill: parent
        anchors.margins: card.pad
        spacing: 18

        // ---------- 左：指标本体 ----------
        Column {
            id: leftBlock
            width: 196
            spacing: 6

            Row {
                spacing: 8
                WeatherIcon {
                    key: card.iconKey
                    size: 26
                    theme: card.theme
                    anchors.verticalCenter: parent.verticalCenter
                }
                Text {
                    text: card.title
                    font.pixelSize: 14
                    font.weight: Font.DemiBold
                    color: card.lt ? "#1C2B4A" : "#FFFFFF"
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            Row {
                spacing: 5
                Text {
                    id: bigValue
                    text: card.value
                    font.pixelSize: 34
                    font.weight: Font.DemiBold
                    font.family: "Segoe UI"
                    color: card.lt ? "#1C2B4A" : "#FFFFFF"
                }
                Text {
                    text: card.unit
                    font.pixelSize: 13
                    color: card.lt ? "#8C1C2B4A" : "#A6FFFFFF"
                    anchors.baseline: bigValue.baseline
                }
            }

            Text {
                text: card.sub
                font.pixelSize: 12
                color: card.lt ? "#991C2B4A" : "#B3FFFFFF"
            }

            Item { width: 1; height: 2 }

            Text {
                text: card.t("未来 48 小时")
                font.pixelSize: 11
                color: card.lt ? "#731C2B4A" : "#8CFFFFFF"
            }

            Row {
                spacing: 14
                Text {
                    text: card.t("最低 ") + (card.range.has ? (Math.round(card.range.rawLo * 10) / 10) + (card.mode === "moon" ? "°" : card.unit) : "--")
                    font.pixelSize: 11
                    color: card.lt ? "#991C2B4A" : "#A6FFFFFF"
                }
                Text {
                    text: card.t("最高 ") + (card.range.has ? (Math.round(card.range.rawHi * 10) / 10) + (card.mode === "moon" ? "°" : card.unit) : "--")
                    font.pixelSize: 11
                    color: card.lt ? "#991C2B4A" : "#A6FFFFFF"
                }
            }
        }

        // ---------- 右：48 小时序列 ----------
        Item {
            id: chart
            width: parent.width - leftBlock.width - 18
            height: parent.height

            readonly property int n: card._last ? card._last.length : 48
            readonly property real colW: n > 0 ? chart.width / n : 0
            readonly property real baseY: chart.height - 30
            readonly property real topY: 26
            readonly property real maxBar: chart.baseY - chart.topY
            readonly property bool isMoon: card.mode === "moon"
            readonly property real span: card.range.hi - card.range.lo
            readonly property real zeroY: isMoon && span > 0
                                           ? chart.baseY - (0 - card.range.lo) / span * chart.maxBar
                                           : chart.baseY

            // 地平线（月亮模式）
            Rectangle {
                visible: chart.isMoon
                x: 0
                y: chart.zeroY
                width: chart.width
                height: 1
                color: card.lt ? "#221C2B4A" : "#33FFFFFF"
            }

            // 基线
            Rectangle {
                x: 0
                y: chart.baseY + 1
                width: chart.width
                height: 1
                color: card.lt ? "#141C2B4A" : "#1FFFFFFF"
            }

            Repeater {
                model: card._last

                Item {
                    width: chart.colW
                    height: chart.height
                    x: index * chart.colW

                    // 时间：每 3 小时标一个，避免 48 列挤成一团
                    Text {
                        visible: index === 0 || index % 3 === 0
                        width: Math.max(parent.width, 34)
                        x: (parent.width - width) / 2
                        y: 2
                        horizontalAlignment: Text.AlignHCenter
                        text: index === 0 ? card.t("现在") : modelData.t
                        font.pixelSize: 9
                        color: index === 0 ? (card.lt ? "#007AFF" : "#8FD4FF")
                                           : (card.lt ? "#661C2B4A" : "#73FFFFFF")
                    }

                    readonly property real v: (modelData.v === null || modelData.v === undefined)
                                              ? NaN : Number(modelData.v)
                    readonly property real norm: {
                        if (isNaN(v)) return 0
                        if (chart.isMoon) return Math.max(0.02, Math.min(1.0, Math.abs(v) / chart.span))
                        var k = (v - card.range.lo) / chart.span
                        return Math.max(0.05, Math.min(1.0, k))
                    }

                    Rectangle {
                        width: Math.max(4, Math.min(chart.colW * 0.56, 11))
                        x: (parent.width - width) / 2
                        radius: width / 2
                        height: isNaN(parent.v) ? 3 : Math.max(3, parent.norm * chart.maxBar)
                        y: {
                            if (isNaN(parent.v)) return chart.baseY - 3
                            if (chart.isMoon) return parent.v >= 0 ? chart.zeroY - height : chart.zeroY
                            return chart.baseY - height
                        }
                        color: index === 0
                               ? (card.lt ? "#007AFF" : "#8FD4FF")
                               : (card.lt ? "#592F7CF6" : "#6690C8FF")
                    }

                    // 数值：每 3 小时标一个
                    Text {
                        visible: index === 0 || index % 3 === 0
                        width: Math.max(parent.width, 34)
                        x: (parent.width - width) / 2
                        y: chart.baseY + 6
                        horizontalAlignment: Text.AlignHCenter
                        text: isNaN(parent.v) ? "--"
                              : (chart.isMoon ? Math.round(parent.v) + "°" : "" + parent.v)
                        font.pixelSize: 9
                        color: card.lt ? "#8C1C2B4A" : "#99FFFFFF"
                    }
                }
            }

            Text {
                anchors.centerIn: parent
                visible: card._last.length === 0
                text: card.t("暂无逐小时数据")
                font.pixelSize: 12
                color: card.lt ? "#731C2B4A" : "#8CFFFFFF"
            }
        }
    }

    // ---------- 关闭 ----------
    Rectangle {
        width: 26
        height: 26
        radius: 13
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.rightMargin: 6 - card.pad
        anchors.topMargin: 6 - card.pad
        color: closeArea.containsMouse
               ? (card.lt ? "#141C2B4A" : "#26FFFFFF")
               : "transparent"

        Text {
            anchors.centerIn: parent
            text: "✕"
            font.pixelSize: 12
            color: card.lt ? "#991C2B4A" : "#B3FFFFFF"
        }

        MouseArea {
            id: closeArea
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: card.closeRequested()
        }
    }
    } // contentWrap
}
