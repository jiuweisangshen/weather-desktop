import QtQuick 2.15

// 指标磁贴：图标 + 标签 + 数值 + 副信息
// 悬停交互由 GlassCard 统一处理：只叠加极淡高光，不做缩放/位移，避免整卡重绘卡顿。
GlassCard {
    id: tile
    property string iconKey: ""
    property string label: ""
    property string value: "--"
    property string sub: ""
    property color valueColor: tile.theme === "light" ? "#1C2B4A" : "#FFFFFF"
    // theme 继承自 GlassCard 的 theme 属性（重复声明会让 GlassCard 内部 lt 读不到浅色）
    // 该磁贴是否正处于放大展开状态
    property bool active: false

    signal clicked()

    width: parent.width
    height: 132
    pad: 14
    radius: 20

    // 悬停交给 GlassCard 统一处理（只叠高光，不做缩放），
    // 避免 MetricTile 再叠加 1.03 缩放导致卡片“浮太高”和渐变重绘卡顿。

    Column {
        anchors.fill: parent
        spacing: 7

        WeatherIcon {
            key: tile.iconKey
            size: 30
            theme: tile.theme
        }
        Text {
            text: tile.label
            font.pixelSize: 12
            color: tile.theme === "light" ? "#9E1C2B4A" : "#B8FFFFFF"
        }
        Row {
            spacing: 4
            Text {
                id: valueText
                text: tile.value
                font.pixelSize: 21
                font.weight: Font.DemiBold
                color: tile.valueColor
            }
            Text {
                text: tile.sub
                font.pixelSize: 12
                color: tile.theme === "light" ? "#8C1C2B4A" : "#A6FFFFFF"
                anchors.baseline: valueText.baseline
            }
        }
    }

    // 选中态：底部一条细亮线
    Rectangle {
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 6
        width: tile.active ? 26 : 0
        height: 2
        radius: 1
        color: tile.theme === "light" ? "#007AFF" : "#8FD4FF"
        Behavior on width {
            NumberAnimation { duration: 220; easing.type: Easing.OutCubic }
        }
    }

    // 点击展开 24/48 小时详情（放在内容层之上，编辑模式的拖动层仍在上层）
    MouseArea {
        anchors.fill: parent
        z: 2
        acceptedButtons: Qt.LeftButton
        cursorShape: Qt.PointingHandCursor
        onClicked: tile.clicked()
    }
}
