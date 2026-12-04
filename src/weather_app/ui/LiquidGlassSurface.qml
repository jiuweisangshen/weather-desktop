import QtQuick 2.15
import QtQuick.Window 2.15

pragma ComponentBehavior: Bound

// 小尺寸液态玻璃底层：真正的背景折射 + 色散 + 光源 + 指针高光 + 按压涟漪。
// 只负责光学材质，交互/图标由 LiquidGlassButton 或窗口控制胶囊负责。
Item {
    id: surf

    property int radius: Math.round(height / 2)
    property string theme: "dark"
    property bool hovered: false
    property real hoverLevel: 0
    property real pressLevel: 0
    property point pressPoint: Qt.point(width / 2, height / 2)
    property real ripple: 0
    // 按钮悬浮/按压时只做视觉缩放，背景采样仍保持 1:1
    property real visualScale: 1.0
    property vector3d accentRGB: Qt.vector3d(0.23, 0.51, 0.96)
    property real accentAlpha: 0

    readonly property bool lt: surf.theme === "light"
    readonly property bool glassReady: glassWindowItem ? !!glassWindowItem.glassReady : false

    property var glassWindowItem: null
    property Item bgTexture: glassWindowItem ? glassWindowItem.glassTexture : null
    property Item bgRoot: glassWindowItem ? glassWindowItem.glassRoot : null
    property Item bgRef: bgRoot ? bgRoot
                                : (glassWindowItem ? glassWindowItem.contentItem : null)
    property vector2d cardPos: Qt.vector2d(0, 0)

    readonly property real brightness: {
        if (!glassWindowItem) return 1.0
        var b = Number(glassWindowItem.hoverBrightness)
        return isNaN(b) ? 1.0 : b
    }
    readonly property bool followOn: glassWindowItem ? glassWindowItem.mouseFollow !== false : true
    readonly property real shaderHover: {
        if (!surf.hovered) return 0.0
        if (!surf.followOn) return 0.0
        return Math.max(0.0, Math.min(2.0, surf.hoverLevel * surf.brightness))
    }
    readonly property real shaderBlend: {
        if (!surf.followOn || !glassWindowItem) return 0.0
        return Math.max(0.0, Math.min(1.0, Number(glassWindowItem.lightBlend) || 0))
    }

    function bindWindow() {
        if (!glassWindowItem) {
            var w = Window.window
            if (!w) w = surf.window
            glassWindowItem = w
        }
    }

    Timer {
        interval: 120
        repeat: true
        running: !surf.glassWindowItem
        onTriggered: surf.bindWindow()
    }

    property var hookedItems: []
    function hookChain() {
        var it = surf.parent
        while (it) {
            if (surf.hookedItems.indexOf(it) < 0) {
                try {
                    if (it.xChanged) it.xChanged.connect(surf.refreshPos)
                    if (it.yChanged) it.yChanged.connect(surf.refreshPos)
                    if (it.widthChanged) it.widthChanged.connect(surf.refreshPos)
                    if (it.heightChanged) it.heightChanged.connect(surf.refreshPos)
                } catch (e) {
                }
                surf.hookedItems.push(it)
            }
            it = it.parent
        }
    }

    function refreshPos() {
        if (!bgRef) return
        var c = surf.mapToItem(bgRef, surf.width / 2, surf.height / 2)
        var nx = c.x - surf.width / 2
        var ny = c.y - surf.height / 2
        if (Math.abs(nx - surf.cardPos.x) > 0.01 || Math.abs(ny - surf.cardPos.y) > 0.01)
            surf.cardPos = Qt.vector2d(nx, ny)
    }

    Component.onCompleted: {
        bindWindow()
        hookChain()
        refreshPos()
    }
    onParentChanged: { hookChain(); refreshPos() }
    onXChanged: refreshPos()
    onYChanged: refreshPos()
    onWidthChanged: refreshPos()
    onHeightChanged: refreshPos()
    onBgRefChanged: refreshPos()

    Connections {
        target: surf.bgRef
        function onWidthChanged() { surf.refreshPos() }
        function onHeightChanged() { surf.refreshPos() }
    }

    Timer {
        interval: 200
        repeat: true
        running: surf.visible && surf.bgTexture !== null
        onTriggered: surf.refreshPos()
    }

    Behavior on hoverLevel {
        NumberAnimation { duration: 190; easing.type: Easing.OutCubic }
    }
    Behavior on pressLevel {
        NumberAnimation { duration: 95; easing.type: Easing.OutCubic }
    }

    // 玻璃就绪前的兜底，避免启动瞬间出现全透明按钮
    Rectangle {
        anchors.fill: parent
        radius: surf.radius
        visible: !surf.glassReady || !surf.bgTexture
        color: surf.lt ? "#2EFFFFFF" : "#1FFFFFFF"
        border.width: 1
        border.color: surf.lt ? "#66FFFFFF" : "#3DFFFFFF"
        gradient: Gradient {
            GradientStop { position: 0.0; color: surf.lt ? "#4DFFFFFF" : "#26FFFFFF" }
            GradientStop { position: 0.55; color: surf.lt ? "#24FFFFFF" : "#14FFFFFF" }
            GradientStop { position: 1.0; color: surf.lt ? "#12FFFFFF" : "#08FFFFFF" }
        }
    }

    Loader {
        anchors.fill: parent
        active: surf.glassReady && !!surf.bgTexture
        sourceComponent: Component {
            ShaderEffect {
                anchors.fill: parent

                property variant bg: surf.bgTexture
                property vector2d winSize: surf.bgRef
                                           ? Qt.vector2d(surf.bgRef.width, surf.bgRef.height)
                                           : Qt.vector2d(1, 1)
                property vector2d cardPos: surf.cardPos
                property vector2d cardSize: Qt.vector2d(surf.width, surf.height)
                property real radius: surf.radius
                property real hover: surf.shaderHover
                property real press: surf.pressLevel
                property vector2d pressPos: Qt.vector2d(surf.pressPoint.x, surf.pressPoint.y)
                property real refract: (glassWindowItem && glassWindowItem.glassRefraction !== undefined)
                                       ? glassWindowItem.glassRefraction : 20.0
                property real light: surf.lt ? 1.0 : 0.0
                property real cardScale: surf.visualScale
                property vector2d sunDir: glassWindowItem ? glassWindowItem.sunDir : Qt.vector2d(-0.6, -0.8)
                property real sunLevel: glassWindowItem ? glassWindowItem.sunLevel : 1.0
                property real lightBlend: surf.shaderBlend
                property vector2d mouseScreen: (glassWindowItem && glassWindowItem.glassMousePos)
                                               ? glassWindowItem.glassMousePos
                                               : Qt.vector2d(surf.cardPos.x + surf.width * 0.5,
                                                             surf.cardPos.y + surf.height * 0.5)
                property vector3d accentRGB: surf.accentRGB
                property real accentAlpha: surf.accentAlpha
                property real ripple: surf.ripple

                fragmentShader: "liquid_button.frag.qsb"
            }
        }
    }
}
