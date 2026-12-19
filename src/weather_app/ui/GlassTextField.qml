import QtQuick 2.15
import QtQuick.Controls 2.15
import QtQuick.Window 2.15

// 设置页用的玻璃输入框：圆角薄玻璃、聚焦描边、可选密码模式。
Item {
    id: field

    property alias text: input.text
    property string placeholder: ""
    property string theme: "dark"
    property bool password: false
    property bool reveal: false
    property bool readOnly: false
    property var validator: null
    property alias input: input
    signal edited()

    readonly property bool lt: field.theme === "light"
    implicitHeight: 38
    height: 38

    Rectangle {
        anchors.fill: parent
        radius: 12
        color: field.lt ? "#40FFFFFF" : "#16FFFFFF"
        border.width: 1
        border.color: input.activeFocus
                      ? (field.lt ? "#B31E6FD9" : "#B37DD3FC")
                      : (field.lt ? "#4D1C2B4A" : "#2EFFFFFF")
        Behavior on border.color { ColorAnimation { duration: 140 } }
        Rectangle {
            anchors.fill: parent
            anchors.margins: 1
            radius: 11
            color: "transparent"
            border.width: 1
            border.color: field.lt ? "#59FFFFFF" : "#14FFFFFF"
        }
    }

    TextField {
        id: input
        anchors.fill: parent
        anchors.leftMargin: 12
        anchors.rightMargin: 12
        background: Item {}
        color: field.lt ? "#1C2B4A" : "#FFFFFF"
        placeholderText: field.placeholder
        placeholderTextColor: field.lt ? "#7A879B" : "#8C9AAE"
        font.pixelSize: 12
        verticalAlignment: Text.AlignVCenter
        selectByMouse: true
        readOnly: field.readOnly
        echoMode: (field.password && !field.reveal) ? TextInput.Password : TextInput.Normal
        validator: field.validator
        onTextEdited: field.edited()
    }

    // 右键菜单：接管 TextField 自带的那个系统菜单，改用 GlassMenu（Win11 样式）。
    // 只认右键，左键照常落到输入框里，选中/光标不受影响。
    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.RightButton
        onPressed: function (mouse) {
            input.forceActiveFocus()
            var p = field.mapToItem(null, mouse.x, mouse.y)
            var win = field.Window.window
            if (win && typeof win.showTextMenu === "function")
                win.showTextMenu(input, p.x, p.y)
        }
    }
}
