#version 440

// 抗锯齿圆角描边（SDF 画环）。
// QML 的 Rectangle 在非整数 DPR（本机 1.25）下画 1px 圆角边框会掉像素点，
// 36px 的小圆按钮上尤其明显；这里用距离场 + 像素导数归一化，
// 任意尺寸/缩放下都是连续的一条线。
// 注意：uniform 名必须和 QML 里 ShaderEffect 的 property 名完全一致。

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec2 sz;      // 控件尺寸
    float rad;    // 圆角半径
    float lw;     // 线宽（逻辑像素）
    vec4 cl;      // 描边颜色（含 alpha）
};

float sdRoundRect(vec2 p, vec2 b, float r) {
    vec2 q = abs(p) - b + vec2(r);
    return length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0) - r;
}

void main() {
    vec2 c = sz * 0.5;
    vec2 p = qt_TexCoord0 * sz;
    // 0.75 让边线略靠内，外缘不会被裁掉
    float d = sdRoundRect(p - c, c - vec2(0.75), rad);
    float w = max(length(vec2(dFdx(d), dFdy(d))), 1e-4);
    float dpx = d / w;              // 归一成像素数

    float halfw = lw * 0.5;
    float t = abs(dpx) - halfw;     // 0 = 环中心线
    // t < 0 落在环内；向外 1px 平滑过渡，避免硬边
    float a = 1.0 - smoothstep(-0.5, 1.0, t);

    float alpha = a * cl.a * qt_Opacity;
    if (alpha < 0.002)
        discard;
    // ShaderEffect 默认预乘 alpha
    fragColor = vec4(cl.rgb * alpha, alpha);
}
