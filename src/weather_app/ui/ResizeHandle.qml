import QtQuick 2.15
import QtQuick.Window 2.15

// 无边框窗口的边缘/四角缩放手柄。
//   · 放在主窗口根层（不在 chrome 的圆角裁剪范围内，也不被顶栏/滚动条遮挡）
//   · 按下时优先交给系统原生缩放（Windows 下平滑跟手、可贴边）；不存在时走手动兜底
//   · edges 取值：Qt.LeftEdge / Qt.RightEdge / Qt.TopEdge / Qt.BottomEdge 可任意组合
MouseArea {
    id: handle

    property var win: null
    property int edges: Qt.LeftEdge
    property int band: 7        // 直边可抓取宽度
    property int cornerSize: 16 // 四角可抓取范围

    readonly property bool _l: (edges & Qt.LeftEdge) !== 0
    readonly property bool _r: (edges & Qt.RightEdge) !== 0
    readonly property bool _t: (edges & Qt.TopEdge) !== 0
    readonly property bool _b: (edges & Qt.BottomEdge) !== 0
    readonly property bool _corner: (_l || _r) && (_t || _b)

    // 自定位：四角 16x16；左右竖条/上下横条避开四角区域
    width: _corner ? cornerSize
                   : ((_l || _r) ? band : Math.max(0, (win ? win.width : 0) - cornerSize * 2))
    height: _corner ? cornerSize
                    : ((_t || _b) ? band : Math.max(0, (win ? win.height : 0) - cornerSize * 2))
    x: _l ? 0 : (_r ? Math.max(0, (win ? win.width : 0) - width) : cornerSize)
    y: _t ? 0 : (_b ? Math.max(0, (win ? win.height : 0) - height) : cornerSize)

    visible: !!win && win.visibility !== Window.Maximized
             && win.visibility !== Window.FullScreen
             && win.visibility !== Window.Minimized
    enabled: visible
    acceptedButtons: Qt.LeftButton
    preventStealing: true
    hoverEnabled: true
    cursorShape: _corner
                 ? (((_l && _t) || (_r && _b)) ? Qt.SizeFDiagCursor : Qt.SizeBDiagCursor)
                 : ((_l || _r) ? Qt.SizeHorCursor : Qt.SizeVerCursor)

    // 手动兜底拖动状态（屏幕全局坐标）
    property bool _manual: false
    property real _gx0: 0
    property real _gy0: 0
    property real _ox: 0
    property real _oy: 0
    property real _ow: 0
    property real _oh: 0

    onPressed: function (mouse) {
        if (!win)
            return
        _ox = win.x
        _oy = win.y
        _ow = win.width
        _oh = win.height
        _gx0 = win.x + mouse.x
        _gy0 = win.y + mouse.y
        _manual = false
        var ok = false
        try { ok = backend.beginSystemResize(win, edges) } catch (e) { ok = false }
        _manual = !ok
    }

    onPositionChanged: function (mouse) {
        if (!pressed || !_manual || !win)
            return
        var gx = win.x + mouse.x
        var gy = win.y + mouse.y
        var dx = gx - _gx0
        var dy = gy - _gy0
        var minW = Math.max(1, win.minimumWidth || 1)
        var minH = Math.max(1, win.minimumHeight || 1)
        var nx = _ox
        var ny = _oy
        var nw = _ow
        var nh = _oh
        if (_l) {
            nw = Math.max(minW, _ow - dx)
            nx = _ox + _ow - nw
        } else if (_r) {
            nw = Math.max(minW, _ow + dx)
        }
        if (_t) {
            nh = Math.max(minH, _oh - dy)
            ny = _oy + _oh - nh
        } else if (_b) {
            nh = Math.max(minH, _oh + dy)
        }
        if (_l || _r)
            win.width = nw
        if (_t || _b)
            win.height = nh
        if (_l)
            win.x = nx
        if (_t)
            win.y = ny
    }

    onReleased: _manual = false
    onCanceled: _manual = false
}
