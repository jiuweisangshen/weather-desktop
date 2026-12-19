import QtQuick 2.15
import QtQuick.Controls 2.15

// Win11 风格文本框右键菜单
//   · 圆角 10、深色/浅色两套、1px 细边、两层低透明度外阴影
//   · 行高 32，hover 时圆角 6 高亮；文字左对齐、快捷键灰色右对齐
//   · 动作直接调 target.cut()/copy()/paste()/selectAll()，target 可以是
//     TextField / TextInput / TextEdit，这三种都有这四个方法
Popup {
    id: menu

    property var target: null
    property string theme: "dark"

    readonly property bool lt: menu.theme === "light"
    // 行高与面板尺寸
    readonly property int rowH: 32
    readonly property int sepH: 9

    width: 178
    padding: 6
    modal: false
    dim: false
    closePolicy: Popup.CloseOnPressOutside | Popup.CloseOnEscape

    function t(s) {
        try { return backend.translate(s) } catch (e) { return s }
    }

    // 打开菜单：gx/gy 为场景坐标（Window 的 contentItem 坐标系与场景坐标一致）
    function popupFor(field, gx, gy) {
        menu.target = field
        var host = menu.parent
        var hw = (host && host.width > 0) ? host.width : 1536
        var hh = (host && host.height > 0) ? host.height : 816
        menu.x = Math.max(6, Math.min(Math.round(gx), hw - menu.width - 6))
        menu.y = Math.max(6, Math.min(Math.round(gy), hh - 162))
        menu.open()
    }

    function hasSelection() {
        return !!(menu.target && menu.target.selectedText && menu.target.selectedText.length > 0)
    }

    function doAction(key) {
        var f = menu.target
        menu.close()
        if (!f)
            return
        if (key === "cut")
            f.cut()
        else if (key === "copy")
            f.copy()
        else if (key === "paste")
            f.paste()
        else if (key === "all")
            f.selectAll()
    }

    // 阴影：Popup 的 padding 留出 6px，可在外圈画两层柔和暗影
    background: Item {
        Rectangle {
            anchors.fill: parent
            anchors.margins: -2
            radius: 14
            color: menu.lt ? "#0D000000" : "#33000000"
        }
        Rectangle {
            anchors.fill: parent
            anchors.topMargin: 2
            anchors.bottomMargin: -1
            radius: 10
            color: menu.lt ? "#12000000" : "#40000000"
        }
        Rectangle {
            anchors.fill: parent
            radius: 10
            color: menu.lt ? "#FCFFFFFF" : "#F2262C38"
            border.width: 1
            border.color: menu.lt ? "#1F1C2B4A" : "#33FFFFFF"
        }
    }

    contentItem: Column {
        id: rows
        width: menu.availableWidth
        spacing: 2

        Repeater {
            model: [
                { k: "cut",   en: menu.hasSelection() },
                { k: "copy",  en: menu.hasSelection() },
                { k: "paste", en: true },
                { k: "sep",   en: false },
                { k: "all",   en: true }
            ]

            // 分隔线
            Item {
                visible: modelData.k === "sep"
                width: rows.width
                height: visible ? menu.sepH : 0

                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    x: 4
                    width: parent.width - 8
                    height: 1
                    color: menu.lt ? "#141C2B4A" : "#1FFFFFFF"
                }
            }

            // 菜单行
            Item {
                visible: modelData.k !== "sep"
                width: rows.width
                height: visible ? menu.rowH : 0

                readonly property bool usable: modelData.en && !(menu.target && menu.target.readOnly)
                readonly property string label: {
                    if (modelData.k === "cut") return menu.t("剪切")
                    if (modelData.k === "copy") return menu.t("复制")
                    if (modelData.k === "paste") return menu.t("粘贴")
                    return menu.t("全选")
                }
                readonly property string hint: {
                    if (modelData.k === "cut") return "Ctrl+X"
                    if (modelData.k === "copy") return "Ctrl+C"
                    if (modelData.k === "paste") return "Ctrl+V"
                    return "Ctrl+A"
                }

                Rectangle {
                    anchors.fill: parent
                    radius: 6
                    color: hoverArea.containsMouse && parent.usable
                           ? (menu.lt ? "#0F1C2B4A" : "#1FFFFFFF")
                           : "transparent"
                }

                Text {
                    x: 12
                    anchors.verticalCenter: parent.verticalCenter
                    text: parent.label
                    font.pixelSize: 13
                    color: parent.usable
                           ? (menu.lt ? "#1C2B4A" : "#F2FFFFFF")
                           : (menu.lt ? "#591C2B4A" : "#59FFFFFF")
                }

                Text {
                    anchors.right: parent.right
                    anchors.rightMargin: 11
                    anchors.verticalCenter: parent.verticalCenter
                    text: parent.hint
                    font.pixelSize: 11
                    color: parent.usable
                           ? (menu.lt ? "#7A879B" : "#9AA6BA")
                           : (menu.lt ? "#331C2B4A" : "#40FFFFFF")
                }

                MouseArea {
                    id: hoverArea
                    anchors.fill: parent
                    hoverEnabled: true
                    enabled: parent.usable
                    acceptedButtons: Qt.LeftButton
                    cursorShape: parent.usable ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onClicked: menu.doAction(modelData.k)
                }
            }
        }
    }

    enter: Transition {
        NumberAnimation { property: "opacity"; from: 0; to: 1; duration: 120; easing.type: Easing.OutCubic }
        NumberAnimation { property: "scale"; from: 0.97; to: 1; duration: 120; easing.type: Easing.OutCubic }
    }
    exit: Transition {
        NumberAnimation { property: "opacity"; from: 1; to: 0; duration: 80 }
    }
    transformOrigin: Item.TopLeft
}