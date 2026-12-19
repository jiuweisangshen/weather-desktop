#version 440

// 月相卡月面：直接用 GLSL 在设备像素上绘制，替代 QML Canvas。
//   · 贴图按真实月面直径裁切，月面边缘与黑色暗面圆盘完全重合，没有透明缝
//   · 暗面用半透明纯黑遮罩压住实拍月面，保留极淡的月海纹理，形成阴影质感
//   · 圆盘边缘 / 明暗交界线都用屏幕导数做抗锯齿，高 DPI 下依然清晰
layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec2 sz;          // 控件尺寸（逻辑像素）
    float phase;      // 0..1 月相
    float darkMask;   // 暗面黑色遮罩不透明度
    float glow;       // 外圈冷光强度
    float discRadius; // 月面半径（逻辑像素）；<=0 时按控件尺寸自动算
};

layout(binding = 1) uniform sampler2D tex;

const float PI2 = 6.28318530718;

void main() {
    vec2 p = qt_TexCoord0 * sz;
    vec2 c = sz * 0.5;
    float R = (discRadius > 1.0) ? discRadius
                                 : max(1.0, min(sz.x, sz.y) * 0.5 - 8.0);
    vec2 d = p - c;
    float r = length(d);

    // 抗锯齿带宽按物理像素走（fwidth 已是每个物理像素的变化量）
    float aa = max(fwidth(r), 1e-5);
    float disc = 1.0 - smoothstep(R - aa * 1.1, R + aa * 0.35, r);

    // 外圈冷光：只留在圆盘之外
    float glowA = 0.0;
    if (glow > 0.001) {
        float g = 1.0 - smoothstep(R * 0.96, R * 1.36, r);
        glowA = g * glow;
    }

    vec3 col = vec3(0.0);
    float alpha = 0.0;

    if (disc > 0.001) {
        // 贴图可见月面半径约为图片半宽的 98.8%；放大 1.2% 让月面正好压到 R 上
        vec2 uv = 0.5 + d / (2.0 * R * 1.0122);
        vec3 texel = texture(tex, uv).rgb;

        // 明暗交界线：|x| = rx * sqrt(1 - y^2)，rx = cos(2πp)
        float side = (phase <= 0.5) ? 1.0 : -1.0;
        float pp = (phase <= 0.5) ? phase : 1.0 - phase;
        float rx = cos(pp * PI2);
        vec2 q = d / R;
        float sy = sqrt(max(0.0, 1.0 - q.y * q.y));
        float t = q.x * side - rx * sy;
        float ta = max(fwidth(t) * 1.1, 0.0025);
        float lit = smoothstep(-ta, ta, t);

        // 暗面：纯黑半透明遮罩；保留 1-darkMask 的月面细节
        vec3 dark = mix(texel, vec3(0.0), clamp(darkMask, 0.0, 1.0));

        // 亮面：球面边缘压暗 + 左上体积光，贴图本身保留实拍纹理
        float edgeShade = smoothstep(0.55, 1.02, length(q));
        vec3 bright = texel * (1.0 - 0.26 * edgeShade);
        float vol = clamp(dot(normalize(q + vec2(1e-4)), normalize(vec2(-0.45, -0.55))), 0.0, 1.0);
        bright *= 0.92 + 0.10 * vol;
        // 晨昏线附近压一层极淡的冷灰，避免亮暗硬切
        bright *= 1.0 - 0.06 * (1.0 - smoothstep(0.0, 0.20, abs(t)));

        col = mix(dark, bright, lit);
        alpha = disc;
    }

    // 预乘 alpha 输出：圆盘 + 外圈冷光
    vec4 outCol = vec4(col * alpha, alpha);
    outCol.rgb += vec3(0.62, 0.78, 1.0) * glowA * (1.0 - alpha);
    outCol.a += glowA * (1.0 - alpha);
    fragColor = outCol * qt_Opacity;
}
