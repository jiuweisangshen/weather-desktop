import QtQuick 2.15

// 地区选择器：国家 → 省/自治区/直辖市 → 市 → 区县，三级联选。
// 目前国家只有中国；以后加别国就在 country 层再挂一级。
// 点到最后一级（区县）直接按选择发起搜索；只选到省/市时点右下角按钮。
Item {
    id: picker
    property string theme: "dark"
    property bool opened: false
    property string lang: "zh-CN"
    // 三个中文名给后端定位用（prov/city/area 可以为空），label 是给搜索框看的本地化文本
    signal picked(string label, string prov, string city, string area)
    signal closed()

    readonly property bool light: theme === "light"
    readonly property color tMain: light ? "#1C2B4A" : "#FFFFFF"
    readonly property color tSub1: light ? "#991C2B4A" : "#B8FFFFFF"
    readonly property color tSub3: light ? "#D91C2B4A" : "#D9FFFFFF"
    readonly property color tDiv: light ? "#1F1C2B4A" : "#26FFFFFF"
    readonly property color rowHov: light ? "#141C2B4A" : "#14FFFFFF"
    readonly property color accent: "#CC2F7CF6"

    property var tree: null
    property int provIdx: -1
    property int cityIdx: -1
    property int areaIdx: -1

    readonly property var provList: (tree && tree.provinces) ? tree.provinces : []
    readonly property var cityList: (provIdx >= 0 && provList[provIdx]) ? provList[provIdx].cities : []
    readonly property var areaList: {
        if (cityIdx >= 0 && cityList[cityIdx]) return cityList[cityIdx].areas
        // 直辖市这类只有空壳市的省：不用等“市”那一列，直接列区县
        if (twoLevel && cityList.length > 0) return cityList[0].areas
        return []
    }

    // 直辖市 / 省直辖县级市这类只有空壳“市”的省：省选完直接把区县铺开，市那一列不显示
    readonly property bool twoLevel: {
        if (provIdx < 0 || !cityList || cityList.length === 0) return false
        for (var i = 0; i < cityList.length; i++)
            if (!shell(cityList[i].zh)) return false
        return true
    }
    property real colW: (cols.width - (twoLevel ? 10 : 20)) / (twoLevel ? 2 : 3)

    function tr(text) {
        try { return backend.translate(text) } catch (e) { return text }
    }

    function name(node) {
        if (!node) return ""
        if (picker.lang === "en") return node.en || node.zh
        if (picker.lang === "zh-TW") return node.tw || node.zh
        return node.zh
    }

    function ensureLoaded() {
        if (tree) return
        try { tree = JSON.parse(backend.regions()) } catch (e) { tree = null }
    }

    // “市辖区 / 县 / 省直辖县级行政区划”这类空壳层级不参与拼接，避免出现“北京市北京市”
    function shell(nameZh) {
        return nameZh === "市辖区" || nameZh === "县" || nameZh === "省"
            || nameZh === "省直辖县级行政区划" || nameZh === "自治区直辖县级行政区划"
    }

    function compose() {
        var p = provIdx >= 0 ? provList[provIdx] : null
        var c = cityIdx >= 0 ? cityList[cityIdx] : null
        var a = areaIdx >= 0 ? areaList[areaIdx] : null
        if (!p) return ""
        var q = p.zh
        if (c && !shell(c.zh) && c.zh !== p.zh) q += c.zh
        if (a) q += a.zh
        return q
    }

    function crumb() {
        var p = provIdx >= 0 ? provList[provIdx] : null
        var c = cityIdx >= 0 ? cityList[cityIdx] : null
        var a = areaIdx >= 0 ? areaList[areaIdx] : null
        var parts = [tr("中国")]
        if (p) parts.push(name(p))
        if (c && !shell(c.zh) && c.zh !== (p ? p.zh : "")) parts.push(name(c))
        if (a) parts.push(name(a))
        return parts.join("  ›  ")
    }

    // 搜索框里显示的文本（按当前语言）
    function label() {
        var p = provIdx >= 0 ? provList[provIdx] : null
        var c = cityIdx >= 0 ? cityList[cityIdx] : null
        var a = areaIdx >= 0 ? areaList[areaIdx] : null
        var parts = []
        if (p) parts.push(name(p))
        if (c && !shell(c.zh) && c.zh !== (p ? p.zh : "")) parts.push(name(c))
        if (a) parts.push(name(a))
        return picker.lang === "en" ? parts.join(", ") : parts.join("")
    }

    // 把当前选中项交给后端：给的是中文名（数据源语言），显示用 label
    function commit() {
        var p = provIdx >= 0 ? provList[provIdx] : null
        var c = cityIdx >= 0 ? cityList[cityIdx] : null
        var a = areaIdx >= 0 ? areaList[areaIdx] : null
        if (!p) return
        var pz = p.zh
        var cz = (c && c.zh !== p.zh) ? c.zh : ""
        var az = a ? a.zh : ""
        picker.picked(picker.label(), pz, cz, az)
        picker.opened = false
    }

    onOpenedChanged: if (opened) ensureLoaded()

    visible: opened
    opacity: opened ? 1 : 0
    Behavior on opacity { NumberAnimation { duration: 130; easing.type: Easing.OutCubic } }

    FrostedPanel {
        anchors.fill: parent
        cornerRadius: 14
        tint: picker.light ? "#F2F5FAFE" : "#F20B1224"
        borderColor: picker.light ? "#66FFFFFF" : "#38FFFFFF"
    }

    // ---------- 标题 ----------
    Item {
        id: head
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        height: 42

        Text {
            anchors.left: parent.left
            anchors.leftMargin: 16
            anchors.verticalCenter: parent.verticalCenter
            text: picker.tr("选择地区")
            font.pixelSize: 14
            font.weight: Font.DemiBold
            color: picker.tMain
        }
        Text {
            anchors.right: closeArea.left
            anchors.rightMargin: 8
            anchors.verticalCenter: parent.verticalCenter
            text: picker.crumb()
            font.pixelSize: 11
            color: picker.tSub1
            elide: Text.ElideLeft
            width: Math.max(0, parent.width - 200)
            horizontalAlignment: Text.AlignRight
        }
        Item {
            id: closeArea
            width: 30
            height: 30
            anchors.right: parent.right
            anchors.rightMargin: 10
            anchors.verticalCenter: parent.verticalCenter
            Rectangle {
                anchors.fill: parent
                radius: 15
                color: closeHov.containsMouse ? picker.rowHov : "transparent"
            }
            Image {
                anchors.centerIn: parent
                source: "file:///" + res.replace(/\\/g, "/") + "/icons/svg/" +
                        (picker.light ? "light" : "dark") + "/close.svg"
                sourceSize: Qt.size(13, 13)
                opacity: 0.8
            }
            MouseArea {
                id: closeHov
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    picker.opened = false
                    picker.closed()
                }
            }
        }

        Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            height: 1
            color: picker.tDiv
        }
    }

    // ---------- 国家行（暂时只有中国） ----------
    Item {
        id: countryRow
        anchors.top: head.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        height: 34

        Text {
            id: countryLabel
            anchors.left: parent.left
            anchors.leftMargin: 16
            anchors.verticalCenter: parent.verticalCenter
            text: picker.tr("国家")
            font.pixelSize: 12
            color: picker.tSub1
        }
        Rectangle {
            anchors.left: countryLabel.right
            anchors.leftMargin: 12
            anchors.verticalCenter: parent.verticalCenter
            width: 92
            height: 24
            radius: 12
            color: picker.accent
            border.width: 1
            border.color: "#93C5FD"
            Text {
                anchors.centerIn: parent
                text: picker.lang === "en" ? "China" : (picker.lang === "zh-TW" ? "中國" : "中国")
                font.pixelSize: 12
                color: "#FFFFFF"
            }
        }
    }

    // ---------- 三列 ----------
    Item {
        id: cols
        anchors.top: countryRow.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: foot.top
        anchors.leftMargin: 14
        anchors.rightMargin: 14

        Row {
            anchors.fill: parent
            spacing: 10

            // 省 / 自治区 / 直辖市
            Column {
                width: picker.colW
                height: parent.height

                Text {
                    text: picker.tr("省 / 直辖市")
                    font.pixelSize: 10
                    color: picker.tSub3
                    height: 20
                    verticalAlignment: Text.AlignVCenter
                }
                Rectangle {
                    width: parent.width
                    height: parent.height - 20
                    radius: 10
                    color: picker.light ? "#3DFFFFFF" : "#12FFFFFF"
                    border.width: 1
                    border.color: picker.tDiv
                    clip: true

                    ListView {
                        id: provView
                        anchors.fill: parent
                        anchors.margins: 4
                        clip: true
                        model: picker.provList
                        boundsBehavior: Flickable.StopAtBounds
                        delegate: Rectangle {
                            width: provView.width
                            height: 30
                            radius: 7
                            color: picker.provIdx === index ? picker.accent
                                   : (provHov.containsMouse ? picker.rowHov : "transparent")
                            Text {
                                anchors.left: parent.left
                                anchors.leftMargin: 10
                                anchors.right: parent.right
                                anchors.rightMargin: 8
                                anchors.verticalCenter: parent.verticalCenter
                                text: picker.name(modelData)
                                elide: Text.ElideRight
                                font.pixelSize: 13
                                color: picker.provIdx === index ? "#FFFFFF" : picker.tMain
                            }
                            MouseArea {
                                id: provHov
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    picker.provIdx = index
                                    picker.areaIdx = -1
                                    var cl = picker.provList[index].cities || []
                                    // 只有空壳市的省（直辖市）：自动选上，区县列直接可用
                                    picker.cityIdx = (cl.length === 1 && picker.shell(cl[0].zh)) ? 0 : -1
                                    cityView.positionViewAtBeginning()
                                    areaView.positionViewAtBeginning()
                                }
                            }
                        }
                    }
                }
            }

            // 市
            Column {
                width: picker.colW
                height: parent.height
                visible: !picker.twoLevel

                Text {
                    text: picker.tr("市 / 地区")
                    font.pixelSize: 10
                    color: picker.tSub3
                    height: 20
                    verticalAlignment: Text.AlignVCenter
                }
                Rectangle {
                    width: parent.width
                    height: parent.height - 20
                    radius: 10
                    color: picker.light ? "#3DFFFFFF" : "#12FFFFFF"
                    border.width: 1
                    border.color: picker.tDiv
                    clip: true

                    ListView {
                        id: cityView
                        anchors.fill: parent
                        anchors.margins: 4
                        clip: true
                        model: picker.cityList
                        boundsBehavior: Flickable.StopAtBounds
                        delegate: Rectangle {
                            width: cityView.width
                            height: 30
                            radius: 7
                            color: picker.cityIdx === index ? picker.accent
                                   : (cityHov.containsMouse ? picker.rowHov : "transparent")
                            Text {
                                anchors.left: parent.left
                                anchors.leftMargin: 10
                                anchors.right: parent.right
                                anchors.rightMargin: 8
                                anchors.verticalCenter: parent.verticalCenter
                                text: picker.name(modelData)
                                elide: Text.ElideRight
                                font.pixelSize: 13
                                color: picker.cityIdx === index ? "#FFFFFF" : picker.tMain
                            }
                            MouseArea {
                                id: cityHov
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    picker.cityIdx = index
                                    picker.areaIdx = -1
                                    areaView.positionViewAtBeginning()
                                    // 没有下一级的（省直辖县级市等）直接选走
                                    if (!modelData.areas || modelData.areas.length === 0) {
                                        picker.commit()
                                    }
                                }
                            }
                        }
                    }

                    Text {
                        anchors.centerIn: parent
                        visible: picker.cityList.length === 0
                        text: picker.tr("先选左边")
                        font.pixelSize: 11
                        color: picker.tSub3
                    }
                }
            }

            // 区 / 县
            Column {
                width: picker.colW
                height: parent.height

                Text {
                    text: picker.tr("区 / 县")
                    font.pixelSize: 10
                    color: picker.tSub3
                    height: 20
                    verticalAlignment: Text.AlignVCenter
                }
                Rectangle {
                    width: parent.width
                    height: parent.height - 20
                    radius: 10
                    color: picker.light ? "#3DFFFFFF" : "#12FFFFFF"
                    border.width: 1
                    border.color: picker.tDiv
                    clip: true

                    ListView {
                        id: areaView
                        anchors.fill: parent
                        anchors.margins: 4
                        clip: true
                        model: picker.areaList
                        boundsBehavior: Flickable.StopAtBounds
                        delegate: Rectangle {
                            width: areaView.width
                            height: 30
                            radius: 7
                            color: picker.areaIdx === index ? picker.accent
                                   : (areaHov.containsMouse ? picker.rowHov : "transparent")
                            Text {
                                anchors.left: parent.left
                                anchors.leftMargin: 10
                                anchors.right: parent.right
                                anchors.rightMargin: 8
                                anchors.verticalCenter: parent.verticalCenter
                                text: picker.name(modelData)
                                elide: Text.ElideRight
                                font.pixelSize: 13
                                color: picker.areaIdx === index ? "#FFFFFF" : picker.tMain
                            }
                            MouseArea {
                                id: areaHov
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    picker.areaIdx = index
                                    picker.commit()
                                }
                            }
                        }
                    }

                    Text {
                        anchors.centerIn: parent
                        visible: picker.areaList.length === 0
                        text: picker.tr("先选中间")
                        font.pixelSize: 11
                        color: picker.tSub3
                    }
                }
            }
        }
    }

    // ---------- 底部 ----------
    Item {
        id: foot
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: 44

        Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            height: 1
            color: picker.tDiv
        }

        Text {
            anchors.left: parent.left
            anchors.leftMargin: 16
            anchors.verticalCenter: parent.verticalCenter
            text: picker.tr("点区县直接搜索")
            font.pixelSize: 11
            color: picker.tSub3
        }

        Rectangle {
            id: goBtn
            anchors.right: parent.right
            anchors.rightMargin: 14
            anchors.verticalCenter: parent.verticalCenter
            width: 118
            height: 30
            radius: 15
            property bool on: picker.cityIdx >= 0
            color: on ? (goHov.containsMouse ? "#E63B8DF7" : picker.accent)
                      : (picker.light ? "#221C2B4A" : "#1FFFFFFF")
            border.width: on ? 0 : 1
            border.color: picker.tDiv
            Text {
                anchors.centerIn: parent
                text: picker.tr("用这个搜索")
                font.pixelSize: 12
                color: goBtn.on ? "#FFFFFF" : picker.tSub1
            }
            MouseArea {
                id: goHov
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: goBtn.on ? Qt.PointingHandCursor : Qt.ArrowCursor
                onClicked: {
                    if (!goBtn.on) return
                    picker.commit()
                }
            }
            Behavior on color { ColorAnimation { duration: 140 } }
        }
    }
}
