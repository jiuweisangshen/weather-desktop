import QtQuick 2.15

// 磨砂底板：给候选栏 / 地区面板这类浮在内容上的小面板用。
// 做法就是“高不透明度的深色底 + 顶部一道极淡的高光 + 细边框”：
//   · 底色足够实，下面的卡片文字不会透上来跟候选文字打架；
//   · 顶部高光和边框保留玻璃质感，跟整体液态玻璃风格一致。
// 不用 ShaderEffectSource 抓背景做模糊：那种做法在抓图/远程桌面下会拖慢甚至卡住，
// 且底色本来就 92% 不透明，模糊几乎看不出来，收益不值这个代价。
Rectangle {
    id: panel
    property color tint: "#EA0B1224"
    property color borderColor: "#33FFFFFF"
    property real sheen: 0.06      // 顶部高光强度，0 关闭
    property real cornerRadius: 12

    radius: panel.cornerRadius
    color: panel.tint
    border.width: 1
    border.color: panel.borderColor
    clip: true

    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        height: parent.height * 0.45
        visible: panel.sheen > 0
        radius: panel.cornerRadius
        gradient: Gradient {
            GradientStop { position: 0.0; color: Qt.rgba(1, 1, 1, panel.sheen) }
            GradientStop { position: 1.0; color: Qt.rgba(1, 1, 1, 0) }
        }
    }
}
