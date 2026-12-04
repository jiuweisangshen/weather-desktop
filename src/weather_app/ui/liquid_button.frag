#version 440

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

// 小尺寸液态玻璃按钮：圆角 SDF、边缘透镜折射、RGB 色散、
// 全窗共享光源、指针镜面高光、按压涟漪与强调色。
layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec2 winSize;
    vec2 cardPos;
    vec2 cardSize;
    float radius;
    float hover;
    float press;
    vec2 pressPos;
    float refract;
    float light;
    float cardScale;
    vec2 sunDir;
    float sunLevel;
    float lightBlend;
    vec2 mouseScreen;
    vec3 accentRGB;
    float accentAlpha;
    float ripple;
};

layout(binding = 1) uniform sampler2D bg;

float sdRoundBox(vec2 p, vec2 b, float r) {
    vec2 q = abs(p) - b + vec2(r);
    return min(max(q.x, q.y), 0.0) + length(max(q, vec2(0.0))) - r;
}

void main() {
    vec2 p = qt_TexCoord0 * cardSize;
    vec2 c = cardSize * 0.5;
    float d = sdRoundBox(p - c, c, radius);
    float alpha = smoothstep(0.75, -0.75, d);
    if (alpha < 0.004) discard;

    float e = 1.0;
    float dx = sdRoundBox(p - c + vec2(e, 0.0), c, radius)
             - sdRoundBox(p - c - vec2(e, 0.0), c, radius);
    float dy = sdRoundBox(p - c + vec2(0.0, e), c, radius)
             - sdRoundBox(p - c - vec2(0.0, e), c, radius);
    vec2 n = normalize(vec2(dx, dy) + vec2(1e-5, 1e-5));

    float edgeDist = max(-d, 0.0);
    // 小按钮的折射带宽相对更大，才能让边缘真正“弯”起来
    float band = min(min(cardSize.x, cardSize.y) * 0.46, 20.0);
    float t = clamp(1.0 - edgeDist / max(band, 0.001), 0.0, 1.0);
    float lens = pow(t, 1.65);
    float strength = clamp(refract, 0.0, 60.0) / 60.0;
    float bend = lens * (2.2 + 9.0 * pow(strength, 1.25));

    vec2 center = cardSize * 0.5;
    vec2 local = p - center;
    // 悬浮/按压缩放时，玻璃背后的背景仍保持原位 1:1
    vec2 screenPos = cardPos + center + local * cardScale - n * bend * cardScale;
    vec2 uv = screenPos / max(winSize, vec2(1.0));

    // RGB 色散让边缘出现极细的冷暖分离，小尺寸下更像真实液体透镜
    const float BLUR_LOD = 0.0;
    vec2 duv = (n * bend * 0.20) / max(winSize, vec2(1.0));
    vec3 col;
    col.r = textureLod(bg, uv + duv, BLUR_LOD).r;
    col.g = textureLod(bg, uv, BLUR_LOD).g;
    col.b = textureLod(bg, uv - duv, BLUR_LOD).b;

    vec3 baseTint = light > 0.5 ? vec3(0.97, 0.985, 1.0) : vec3(0.035, 0.065, 0.13);
    float tintMix = (light > 0.5 ? 0.045 : 0.085) * (0.72 + 0.28 * t);
    col = mix(col, baseTint, tintMix);
    // 激活色/危险色只做很薄的内部染色，避免遮住背景
    col = mix(col, accentRGB, clamp(accentAlpha, 0.0, 1.0) * (0.10 + 0.20 * t));

    // 光源：太阳方向为基底，指针靠近时平滑转向指针（与卡片一致）
    vec2 sunL = normalize(mix(vec2(-0.6, -0.8), sunDir, sunLevel));
    float safeScale = max(cardScale, 0.001);
    vec2 mouseLocal = center + (mouseScreen - cardPos - center) / safeScale;
    vec2 mvec = mouseLocal - center;
    float mlen = length(mvec);
    vec2 mouseDir = mlen > 0.001 ? mvec / mlen : sunL;
    float dirW = smoothstep(3.0, 18.0, mlen);
    vec2 mouseL = normalize(mix(sunL, mouseDir, dirW) + vec2(1e-4, 1e-4));
    float blend = clamp(lightBlend, 0.0, 1.0);
    vec2 L = normalize(mix(sunL, mouseL, blend) + vec2(1e-4, 1e-4));
    float lam = dot(n, L);
    float hi = clamp(lam, 0.0, 1.0);
    float lo = clamp(-lam, 0.0, 1.0);
    float lm = light > 0.5 ? 0.72 : 1.0;

    // 外缘镜面线 + 内侧暗线，形成玻璃厚度
    float line = smoothstep(2.0, 0.15, edgeDist);
    float inner = smoothstep(2.4, 3.6, edgeDist) * (1.0 - smoothstep(4.6, 6.4, edgeDist));
    col += vec3(0.95, 0.98, 1.0) * line * (0.06 + 0.26 * hi) * lm;
    col *= 1.0 - inner * lo * 0.10 * lm;

    // 顶部薄薄一层弧面高光，让 26~36px 的小按钮也有实体感
    float topGloss = (1.0 - smoothstep(0.0, cardSize.y * 0.72, p.y))
                   * (1.0 - smoothstep(0.0, 5.0, edgeDist));
    col += vec3(0.90, 0.96, 1.0) * topGloss * (0.035 + 0.035 * hi) * lm;

    // 指针高光：小半径柔光 + 镜面核，跟随全窗共享光点
    if (hover > 0.001) {
        vec2 md = p - mouseLocal;
        float md2 = dot(md, md);
        float glow = exp(-md2 / 240.0);
        float spec = exp(-md2 / 48.0);
        float side = clamp(dot(n, mouseL), 0.0, 1.0);
        col += vec3(0.86, 0.93, 1.0) * glow * hover * 0.13;
        col += vec3(1.0) * spec * hover * 0.28;
        col += vec3(0.92, 0.97, 1.0) * pow(t, 2.2) * side * hover * 0.10;
    }

    // 按下：整体轻微压暗 + 从落点扩散的液体涟漪
    col *= 1.0 - press * 0.055;
    if (ripple > 0.001) {
        float waveR = (1.0 - ripple) * max(cardSize.x, cardSize.y) * 0.72;
        float dist = length(p - pressPos);
        float ring = exp(-pow((dist - waveR) / 3.2, 2.0));
        col += vec3(0.78, 0.90, 1.0) * ring * ripple * 0.20;
    }

    // 强调色外缘，激活/危险状态更明确
    col += accentRGB * line * clamp(accentAlpha, 0.0, 1.0) * 0.42;

    fragColor = vec4(col, alpha * qt_Opacity);
}
