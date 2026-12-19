import QtQuick 2.15

// 抗锯齿圆角描边：给圆形/胶囊按钮加一圈干净的外框。
// 用 ShaderEffect 画环（ring.frag），不用 Rectangle 的 border——
// 后者在 DPR 1.25 下圆角处会碎成一个个像素点。
Item {
    id: ring

    property real radius: height / 2
    property real lineWidth: 1.4
    property color color: "#55FFFFFF"
    // 环的视觉强度（与颜色 alpha 相乘，方便做悬停渐变）
    property real strength: 1

    ShaderEffect {
        anchors.fill: parent
        fragmentShader: "ring.frag.qsb"
        property vector2d sz: Qt.vector2d(width, height)
        property real rad: ring.radius
        property real lw: ring.lineWidth
        property color cl: ring.color
        opacity: ring.strength
    }
}
