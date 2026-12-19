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

// 连续曲率圆角（squircle）：负值在内部。
// 直边保持笔直；进入转角区后曲率由 0 平滑增长，取代圆弧在切点处的曲率突变。
// 圆角半径接近短边一半（胶囊按钮）时退回圆弧，保持胶囊端头不被压方。
float cornerTerm(vec2 m, float r) {
    if (m.x < 0.001 || m.y < 0.001) return length(m);
    vec2 s = m / r;
    float sx2 = s.x * s.x;
    float sy2 = s.y * s.y;
    return sqrt(sqrt(sx2 * sx2 + sy2 * sy2)) * r;
}

float sdShape(vec2 p, vec2 b, float r) {
    float rr = clamp(r, 0.0, min(b.x, b.y));
    vec2 q = abs(p) - b + vec2(rr);
    float base = min(max(q.x, q.y), 0.0);
    vec2 m = max(q, vec2(0.0));
    float cr = length(m);
    if (rr > 0.5 && rr < 0.95 * min(b.x, b.y)) cr = cornerTerm(m, rr);
    return base + cr - rr;
}

void main() {
    vec2 p = qt_TexCoord0 * cardSize;
    vec2 c = cardSize * 0.5;
    float d = sdShape(p - c, c, radius);

    // 同 glass.frag：squircle 的 SDF 梯度不是 1，必须用屏幕导数归一成真实像素距离，
    // 否则 1px 镜面线和 AA 带在转角处会被压到亚像素，边缘出现逐像素台阶。
    float gd = max(length(vec2(dFdx(d), dFdy(d))), 1e-5);
    float dpx = d / gd;

    // 只留 1px 左右抗锯齿带：轮廓要利落，宽过渡会显得边缘发虚
    float alpha = smoothstep(0.75, -0.75, dpx);
    if (alpha < 0.004) discard;

    float e = 1.0;
    float dx = sdShape(p - c + vec2(e, 0.0), c, radius)
             - sdShape(p - c - vec2(e, 0.0), c, radius);
    float dy = sdShape(p - c + vec2(0.0, e), c, radius)
             - sdShape(p - c - vec2(0.0, e), c, radius);
    vec2 n = normalize(vec2(dx, dy) + vec2(1e-5, 1e-5));

    float edgeDist = max(-dpx, 0.0);
    // —— 液态透镜：把边缘当成一圈半圆倒角，按斯涅尔定律算背景被"掰"多少 ——
    float bezel = clamp(min(cardSize.x, cardSize.y) * 0.30, 6.0, 14.0);
    float x = clamp(edgeDist / bezel, 0.0, 1.0);      // 0 = 贴着外缘，1 = 到倒角内界
    float t = 1.0 - x;                                 // 1 = 外缘，0 = 内侧（给后续高光用）
    // 倒角剖面：半圆，边缘高度 0、内侧高度 1
    float h0 = sqrt(max(1.0 - (1.0 - x) * (1.0 - x), 0.0));
    float x2 = clamp(x + 0.02, 0.0, 1.0);
    float h1 = sqrt(max(1.0 - (1.0 - x2) * (1.0 - x2), 0.0));
    float slope = abs((h1 - h0) / 0.02);               // 边缘陡、内侧平，正是透镜的样子
    float strength = clamp(refract, 0.0, 60.0) / 60.0;
    float depth = 2.0 + 7.0 * pow(strength, 1.15);     // 玻璃"厚度"（像素）
    float t1 = atan(slope * depth / bezel);            // 入射角
    float t2 = asin(clamp(sin(t1) / 1.52, -1.0, 1.0)); // n_glass ≈ 1.52
    float mag = tan(t1 - t2) * (h0 + 1.0) * depth;     // 主折射位移
    float rimMag = 0.55 * pow(t, 3.0) * depth;         // 贴边再加强一点，边缘才"亮"

    vec2 center = cardSize * 0.5;
    vec2 local = p - center;
    vec2 basePos = cardPos + center + local * cardScale;
    // 凸透镜：越靠边，采样越往中心收，透过来的背景就被放大
    vec2 disp = -n * (mag + rimMag) * cardScale;
    // 色散：三个通道走略有不同的玻璃厚度，边缘才有极细的彩边
    const float BLUR_LOD = 0.0;
    vec2 uvG = (basePos + disp) / max(winSize, vec2(1.0));
    vec2 uvR = (basePos - n * (mag * 1.06 + rimMag) * cardScale) / max(winSize, vec2(1.0));
    vec2 uvB = (basePos - n * (mag * 0.94 + rimMag) * cardScale) / max(winSize, vec2(1.0));
    vec3 col;
    col.r = textureLod(bg, uvR, BLUR_LOD).r;
    col.g = textureLod(bg, uvG, BLUR_LOD).g;
    col.b = textureLod(bg, uvB, BLUR_LOD).b;

    // 一层很淡的白膜，让控件比背景"亮一层"，轮廓才有立足点
    vec3 baseTint = light > 0.5 ? vec3(1.0) : vec3(1.0);
    float tintMix = (light > 0.5 ? 0.055 : 0.075);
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

    // 外缘 1px 镜面硬边：用亚像素高斯环，环心压在半像素位置，
    // 这样圆弧上不会出现一格一格的台阶（硬 smoothstep 会出现）
    float line = exp(-pow((edgeDist - 0.85) / 0.95, 2.0));
    // 紧贴内侧的暗线：玻璃厚度靠它，缺了这条整块玻璃就会"塌"在背景里
    float inner = smoothstep(1.0, 1.9, edgeDist) * (1.0 - smoothstep(2.4, 3.4, edgeDist));
    col *= 1.0 - inner * (0.13 + 0.15 * lo) * lm;
    // 上亮下暗的竖向渐变，平面才有实体感
    col *= 1.0 - 0.10 * smoothstep(0.15, 1.0, p.y / max(cardSize.y, 1.0));
    col += vec3(0.97, 0.99, 1.0) * line * (0.15 + 0.45 * hi) * lm;

    // 液体的体感：顶面受光的一层薄膜 + 底部一点点回光，玻璃才不是一块平涂
    float yN = p.y / max(cardSize.y, 1.0);
    float sheen = smoothstep(0.78, 0.06, yN) * (1.0 - line);
    col += vec3(1.0) * sheen * (0.030 + 0.022 * hi) * lm;
    col += vec3(0.66, 0.84, 1.0) * smoothstep(0.42, 1.0, yN) * (1.0 - line) * 0.022 * lm;
    // 指针方向的镜面热点贴着边缘跑，这是"液态"最直接的动感
    float hot = pow(clamp(hi, 0.0, 1.0), 7.0);
    col += vec3(1.0) * hot * line * (0.10 + 0.55 * hover) * lm;

    // 顶部极薄的一层弧面高光（只留一点点，铺开就成雾）
    float topGloss = (1.0 - smoothstep(0.0, cardSize.y * 0.55, p.y))
                   * (1.0 - smoothstep(0.0, 3.0, edgeDist));
    col += vec3(0.90, 0.96, 1.0) * topGloss * (0.018 + 0.020 * hi) * lm;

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
