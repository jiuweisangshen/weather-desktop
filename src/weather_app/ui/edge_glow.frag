#version 440

// 全窗口边缘跑马灯光带 + 整窗淡蓝底光（刷新时短暂出现，结束后淡出）
// 思路：用圆角矩形 SDF 找到"贴着窗口边"的一条带子，再按角度让一个高斯光斑
// 绕着窗口跑；角度用归一化方框算，上下边和左右边的跑速才一致
// （早先直接用 atan(v.y, v.x)，宽窗口上光斑在上/下边一闪而过，看起来"只有左右两侧有"）。
// 另加一层极淡的冷蓝 wash 铺满整窗，刷新时整块界面像被灯照了一下。

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec2 size;        // 窗口尺寸（逻辑像素）
    float radius;     // 窗口圆角
    float time;       // 0..1 循环相位（由 QML 累加）
    float intensity;  // 0..1 总强度（淡入淡出）
    vec4 tint;        // 光带颜色
    vec2 origin;      // 扩散波圆心（刷新按钮中心，像素）
    float ripple;     // 0..1 扩散进度，1 = 扩散结束（不画）
};

float sdRoundRect(vec2 p, vec2 b, float r) {
    vec2 q = abs(p) - b + vec2(r);
    return length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0) - r;
}

void main() {
    vec2 p = qt_TexCoord0 * size;
    vec2 c = size * 0.5;

    // 距窗口边缘的有符号距离（负=内部）
    float d = sdRoundRect(p - c, c - vec2(1.0), radius);
    float w = max(length(vec2(dFdx(d), dFdy(d))), 1e-4);
    float dpx = d / w;              // 归一成"像素数"，否则转角的带子会被压窄

    // 贴边的光带：从边缘向内约 18px 衰减，边缘处最亮
    float edge = max(-dpx, 0.0);
    float band = exp(-pow(edge / 7.0, 2.0));
    // 只在最外 2px 加一条更亮的实线，让跑马灯有"灯泡"感
    float core = exp(-pow(edge / 1.5, 2.0));

    // 沿周长的位置：先把点投到归一化方框上再取角度，
    // 宽窗口的上下边与左右边就拥有相近的角度跨度，光斑绕一周速度均匀。
    vec2 v = p - c;
    vec2 vv = vec2(v.x / max(c.x, 1.0), v.y / max(c.y, 1.0));
    float u = atan(vv.y, vv.x) / 6.2831853;        // -0.5..0.5
    float x = fract(u - time + 0.5) - 0.5;         // -0.5..0.5，0 = 光斑头部
    float head = exp(-pow(x / 0.070, 2.0));
    float tail = exp(-pow((x - 0.15) / 0.19, 2.0)) * 0.38;

    float sweep = clamp(head + tail, 0.0, 1.0);

    // 底色极弱（0.05），主要亮度全交给跑马灯：才是"一束光在跑"而不是"整圈描边"
    float g = band * (0.05 + 2.9 * sweep) + core * sweep * 1.8;
    float a = clamp(g * intensity, 0.0, 1.0) * qt_Opacity;

    // ===== 手点刷新时的扩散波 =====
    // 以刷新按钮为圆心，一圈亮光向外推；推开的地方才亮，没推到的地方保持原样，
    // 所以肉眼看到的是"光从按钮铺满整屏"。推到最远角后这一层消失，
    // 只剩边缘跑马灯继续绕圈转。
    float gate = 1.0;      // 整窗底光的空间门：波扫过才放行
    float rippleRing = 0.0;
    if (ripple < 0.999) {
        float maxR = length(max(origin, size - origin));
        float rad = length(p - origin);
        float rr = ripple * maxR;
        float bandW = max(52.0, maxR * 0.085);
        // 波前：一条明亮的亮环（峰值只到 0.5，够亮但不晃眼），随进度变淡
        rippleRing = exp(-pow((rad - rr) / bandW, 2.0)) * (1.0 - ripple) * 0.50;
        // 波扫过的区域放行底光，波前之外完全不亮
        gate = 1.0 - smoothstep(rr - bandW * 1.4, rr + bandW * 1.4, rad);
    }

    // 整窗淡蓝底光：整块界面像被灯照了一下，随时间轻轻呼吸（一循环两次）。
    // 0.105~0.15 的浅蓝叠在深色背景上大约提亮 15~25 级，肉眼能看见但字不受影响。
    float breathe = 0.5 + 0.5 * sin(6.2831853 * time * 2.0);
    float wash = (0.105 + 0.045 * breathe) * intensity * qt_Opacity * gate;
    // 靠边收掉，避免和外圈光带叠成硬边（d 为负表示在窗口内部，越靠中心越负）
    wash *= smoothstep(0.0, 24.0, -d);

    // ShaderEffect 默认按预乘 alpha 混合，颜色也要乘上 alpha
    float lit = clamp(a + wash + rippleRing * 0.9 * clamp(intensity * 2.2, 0.0, 1.0), 0.0, 1.0);
    float op = lit * qt_Opacity;
    fragColor = vec4(tint.rgb * op, op * tint.a);
}
