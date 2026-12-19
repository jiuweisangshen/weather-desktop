import QtQuick 2.15

// 可复用的液态玻璃小按钮。
// 光学材质来自 LiquidGlassSurface：真实折射、色散、全窗光源、指针高光、按压涟漪；
// 这里负责图标/文字、悬停 1.03（200ms OutCubic）、按压 0.94、激活色和说明气泡。
Item {
    id: btn

    property string iconSource: ""
    property string label: ""
    property string tooltip: ""
    property int iconSize: 18
    property int labelSize: 12
    property string theme: "dark"
    property point pressPoint: Qt.point(width / 2, height / 2)
    property bool active: false
    property bool danger: false
    property bool busy: false
    property bool hovered: false
    property bool pressed: false
    property color accent: "#3B82F6"

    signal clicked()

    readonly property bool lt: btn.theme === "light"
    readonly property bool filled: btn.active || (btn.danger && btn.hovered)
    readonly property color fg: btn.filled ? "#FFFFFF" : (btn.lt ? "#1C2B4A" : "#FFFFFF")
    readonly property color accentColor: btn.danger ? "#E5484D" : btn.accent
    readonly property int contentSpacing: (btn.iconSource !== "" && btn.label !== "") ? 7 : 0

    implicitWidth: btn.label !== ""
                   ? Math.max(36, contentRow.implicitWidth + 24)
                   : 36
    implicitHeight: 36
    width: implicitWidth
    height: 36
    opacity: enabled ? 1.0 : 0.42
    scale: btn.pressed ? 0.94 : (btn.hovered ? 1.03 : 1.0)
    Behavior on scale {
        NumberAnimation {
            duration: btn.pressed ? 95 : 200
            easing.type: Easing.OutCubic
        }
    }

    LiquidGlassSurface {
        id: surface
        anchors.fill: parent
        radius: btn.height / 2
        theme: btn.theme
        hovered: btn.hovered
        hoverLevel: btn.hovered ? 1.0 : 0.0
        pressLevel: btn.pressed ? 1.0 : 0.0
        pressPoint: pressPoint
        visualScale: btn.scale
        accentRGB: Qt.vector3d(btn.accentColor.r, btn.accentColor.g, btn.accentColor.b)
        accentAlpha: btn.active ? 0.46 : (btn.danger && btn.hovered ? 0.78 : 0.0)
    }

    // 未就绪/浅色/激活状态的薄内缘，帮助小按钮在复杂背景上保持轮廓。
    // 用 SDF 着色器画（RingBorder）而不是 Rectangle 的 border：1px 圆角边框在
    // DPR 1.25 下会碎成一圈像素点，这里是一条连续的实线。
    RingBorder {
        anchors.fill: parent
        radius: btn.height / 2
        lineWidth: 1.5
        color: btn.active ? "#D8E8F6FF"
              : (btn.danger && btn.hovered ? "#E6FFD7D9"
              : (btn.lt ? "#84FFFFFF" : "#52FFFFFF"))
        strength: btn.active ? 0.98 : (btn.hovered ? 1.0 : 0.82)
        Behavior on strength { NumberAnimation { duration: 160 } }
    }

    // 危险按钮（关闭）悬停时的液态红底；仍保留玻璃边缘高光
    Rectangle {
        anchors.fill: parent
        anchors.margins: 1
        radius: Math.max(1, btn.height / 2 - 1)
        color: "#E5484D"
        opacity: (btn.danger && btn.hovered) ? 0.86 : 0.0
        Behavior on opacity { NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }
    }

    Row {
        id: contentRow
        anchors.centerIn: parent
        spacing: btn.contentSpacing

        Image {
            id: iconImg
            visible: btn.iconSource !== ""
            source: btn.iconSource
            sourceSize: Qt.size(btn.iconSize, btn.iconSize)
            width: btn.iconSize
            height: btn.iconSize
            fillMode: Image.PreserveAspectFit
            smooth: true
            opacity: btn.filled ? 0.96 : 0.92
            scale: btn.hovered ? 1.07 : 1.0
            Behavior on scale { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
            // 20fps 步进旋转：看起来仍在转，但只有 60fps 的 1/3 重绘量
            Timer {
                interval: 50
                repeat: true
                running: btn.busy
                onTriggered: iconImg.rotation = (iconImg.rotation + 20) % 360
                onRunningChanged: if (!running) iconImg.rotation = 0
            }
        }

        Text {
            id: labelText
            visible: btn.label !== ""
            text: btn.label
            color: btn.fg
            font.pixelSize: btn.labelSize
            font.weight: btn.active ? Font.DemiBold : Font.Normal
            verticalAlignment: Text.AlignVCenter
        }
    }

    MouseArea {
        id: area
        anchors.fill: parent
        enabled: btn.enabled
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        acceptedButtons: Qt.LeftButton
        onEntered: {
            btn.hovered = true
            if (btn.glassWindowItem && btn.glassWindowItem.updateGlassMouse && surface.bgRef) {
                const gp = area.mapToItem(surface.bgRef, area.mouseX, area.mouseY)
                btn.glassWindowItem.updateGlassMouse(Qt.vector2d(gp.x, gp.y))
            }
        }
        onExited: {
            btn.hovered = false
            if (btn.glassWindowItem && btn.glassWindowItem.scheduleGlassMouseRelease)
                btn.glassWindowItem.scheduleGlassMouseRelease()
        }
        onPositionChanged: function (mouse) {
            if (btn.glassWindowItem && btn.glassWindowItem.updateGlassMouse && surface.bgRef) {
                const gp = area.mapToItem(surface.bgRef, mouse.x, mouse.y)
                btn.glassWindowItem.updateGlassMouse(Qt.vector2d(gp.x, gp.y))
            }
        }
        onPressed: function (mouse) {
            btn.pressed = true
            btn.pressPoint = Qt.point(mouse.x, mouse.y)
            surface.pressPoint = btn.pressPoint
            surface.ripple = 1.0
            rippleAnim.restart()
        }
        onReleased: btn.pressed = false
        onCanceled: btn.pressed = false
        onClicked: if (btn.enabled) btn.clicked()
    }

    NumberAnimation {
        id: rippleAnim
        target: surface
        property: "ripple"
        from: 1.0
        to: 0.0
        duration: 520
        easing.type: Easing.OutCubic
    }

    TipBubble {
        text: btn.tooltip
        hovered: btn.hovered && btn.tooltip !== ""
        theme: btn.theme
    }

    // 让按钮在未挂载到主窗口时也能找到共享玻璃纹理
    property var glassWindowItem: surface.glassWindowItem
}
