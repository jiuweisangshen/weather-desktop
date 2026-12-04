import QtQuick 2.15

// 窗口控制段：胶囊内的单个液态玻璃小按钮。
// 默认融入整条胶囊；悬停时浮出一枚真实折射的玻璃小丸，按下出现涟漪。
Item {
    id: seg

    property string kind: "min"       // min / max / close
    property string theme: "dark"
    property bool maximized: false
    // 截图验证用：强制悬停/按压，不依赖真实指针事件
    property bool hoverOverride: false
    property bool pressOverride: false
    property bool hovered: hoverOverride || area.containsMouse
    signal clicked()

    readonly property bool lt: seg.theme === "light"
    readonly property bool danger: seg.kind === "close"
    readonly property color fg: (seg.danger && seg.hovered) ? "#FFFFFF"
                              : (seg.lt ? "#1C2B4A" : "#FFFFFF")

    width: 36
    height: 34
    scale: (area.pressed || seg.pressOverride) ? 0.94 : (seg.hovered ? 1.03 : 1.0)
    Behavior on scale {
        NumberAnimation {
            duration: (area.pressed || seg.pressOverride) ? 95 : 200
            easing.type: Easing.OutCubic
        }
    }

    function tr(text) {
        try { return backend.translate(text) } catch (e) { return text }
    }

    LiquidGlassSurface {
        id: pill
        anchors.fill: parent
        anchors.margins: 2
        radius: 15
        theme: seg.theme
        hovered: seg.hovered
        hoverLevel: seg.hovered ? 1.0 : 0.0
        pressLevel: (area.pressed || seg.pressOverride) ? 1.0 : 0.0
        pressPoint: seg.pressPt
        visualScale: 1.0
        accentRGB: seg.danger ? Qt.vector3d(0.90, 0.28, 0.30)
                              : Qt.vector3d(0.23, 0.51, 0.96)
        accentAlpha: seg.danger ? (seg.hovered ? 1.0 : 0.0) : 0.0
        opacity: (seg.hovered || area.pressed) ? 1.0 : 0.0
        Behavior on opacity { NumberAnimation { duration: 130; easing.type: Easing.OutCubic } }
    }

    // 关闭键的红色液态染色：半透明，保留背后折射与边缘高光
    Rectangle {
        anchors.fill: parent
        anchors.margins: 2
        radius: 15
        color: "#E5484D"
        opacity: (seg.danger && seg.hovered) ? 0.62 : 0.0
        Behavior on opacity { NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }
    }

    // 最小化：一条横线
    Rectangle {
        visible: seg.kind === "min"
        anchors.centerIn: parent
        width: 11
        height: 1.5
        radius: 0.75
        color: seg.fg
    }

    // 最大化 / 还原：两个错位圆角方框
    Item {
        visible: seg.kind === "max"
        anchors.centerIn: parent
        width: 12
        height: 12
        Rectangle {
            x: 2; y: 0
            width: 8; height: 8
            radius: 1.5
            color: "transparent"
            border.color: seg.fg
            border.width: 1.2
            visible: seg.maximized
        }
        Rectangle {
            x: 0; y: 3
            width: 9; height: 9
            radius: 1.5
            color: "transparent"
            border.color: seg.fg
            border.width: 1.2
        }
    }

    // 关闭：两根交叉短线
    Item {
        visible: seg.kind === "close"
        anchors.centerIn: parent
        width: 12
        height: 12
        Rectangle {
            anchors.centerIn: parent
            width: 12; height: 1.5
            radius: 0.75
            rotation: 45
            color: seg.fg
        }
        Rectangle {
            anchors.centerIn: parent
            width: 12; height: 1.5
            radius: 0.75
            rotation: -45
            color: seg.fg
        }
    }

    property point pressPt: Qt.point(width / 2, height / 2)
    NumberAnimation {
        id: rippleAnim
        target: pill
        property: "ripple"
        from: 1.0
        to: 0.0
        duration: 480
        easing.type: Easing.OutCubic
    }

    MouseArea {
        id: area
        anchors.fill: parent
        cursorShape: Qt.PointingHandCursor
        hoverEnabled: true
        acceptedButtons: Qt.LeftButton
        onPressed: function (mouse) {
            seg.pressPt = Qt.point(mouse.x, mouse.y)
            pill.ripple = 1.0
            rippleAnim.restart()
        }
        onClicked: seg.clicked()
    }

    TipBubble {
        text: seg.kind === "min" ? tr("最小化")
            : (seg.kind === "max" ? (seg.maximized ? tr("还原窗口") : tr("最大化"))
                                  : tr("关闭应用"))
        hovered: seg.hovered
        theme: seg.theme
    }
}
