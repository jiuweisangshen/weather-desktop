#version 440

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

// Qt 6 ShaderEffect 要求：qt_Matrix / qt_Opacity 必须位于 block 最前
layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;      // offset 0
    float qt_Opacity;    // offset 64
    vec2 winSize;
    vec2 cardPos;
    vec2 cardSize;
    float radius;
    float hover;
    float light;
    float refract;
    float disperse;
    vec3 tintRGB;
    float tintAlpha;
    float cardScale;
    vec2 sunDir;        // 由时间与太阳位置算出的光源方向（屏幕空间，指向光源）
    float sunLevel;     // 太阳光强度 0~1
    float lightBlend;   // 0=太阳光，1=鼠标跟随光（动画平滑过渡）
    vec2 mouseScreen;   // 全窗口共享的鼠标光点（bgCapture 坐标系）
};

layout(binding = 1) uniform sampler2D bg;

// 连续曲率圆角（squircle）：负值在内部。
// 直边保持笔直；进入转角区后曲率由 0 平滑增长，取代圆弧在切点处的曲率突变。
// 端头半径接近短边一半（胶囊）时退回圆弧，避免把胶囊端头压成方头。
float cornerTerm(vec2 m, float r) {
    // 任一轴为 0 说明还在直边上，必须退化成直线距离，直边不能被拽弯
    if (m.x < 0.001 || m.y < 0.001) return length(m);
    vec2 s = m / r;
    float sx2 = s.x * s.x;
    float sy2 = s.y * s.y;
    // (sx^4 + sy^4)^(1/4)：四次超椭圆，切点处曲率为 0，与直边相接无折角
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

    // 抗锯齿与所有边光带宽都必须用"真实像素距离"，不能直接用 d：
    // squircle 的 SDF 不是单位梯度（直边≈1.0，45° 附近≈0.84，越靠角越小），
    // 拿 d 当像素用会让 AA 带和 1px 镜面线在转角处被压缩到亚像素，
    // 那条亮线就断成一格一格的台阶。用屏幕导数把 d 归一到每像素变化量。
    float gd = max(length(vec2(dFdx(d), dFdy(d))), 1e-5);
    float dpx = d / gd;

    // 1.5px 过渡带，位置以真实边缘为中心
    float alpha = smoothstep(0.75, -0.75, dpx);
    if (alpha < 0.004) discard;

    // 有限差分求 SDF 法线
    float e = 1.0;
    float dx = sdShape(p - c + vec2(e, 0.0), c, radius)
             - sdShape(p - c - vec2(e, 0.0), c, radius);
    float dy = sdShape(p - c + vec2(0.0, e), c, radius)
             - sdShape(p - c - vec2(0.0, e), c, radius);
    vec2 n = normalize(vec2(dx, dy) + vec2(1e-5, 1e-5));

    float edgeDist = max(-dpx, 0.0);
    // 折射只保留贴边很窄的一圈：大卡片上不会把整片背景向中心压缩
    float band = min(min(cardSize.x, cardSize.y) * 0.30, 28.0);
    float t = clamp(1.0 - edgeDist / band, 0.0, 1.0);

    // 边缘折射：0~60 无级强度，默认 20 对应约 3px，保持楼群不变形；
    // 强度提高时只加深最外圈 28px 的镜片弯折，最大约 16px，
    // 不做整卡径向压缩，避免旧版月相卡后的楼群被拉弯。
    float lens = pow(t, 1.8);
    float strength = clamp(refract, 0.0, 60.0) / 60.0;
    float bend = lens * 16.0 * pow(strength, 1.5);
    vec2 center = cardSize * 0.5;
    vec2 local = p - center;
    vec2 lensLocal = local;
    // 卡片放大时玻璃后的背景仍保持原位 1:1，不跟着 scale 放大
    vec2 screenPos = cardPos + center + lensLocal * cardScale - n * bend * cardScale;
    vec2 uv = screenPos / winSize;

    // RGB 色散：R/B 沿法线反方向轻微错开
    // 背景纹理带 mipmap，用 textureLod 直接取模糊层，不增加采样次数
    // LOD 0：半分辨率原图，保留月亮/云层细节；磨砂感主要来自 1/2 抓取
    const float BLUR_LOD = 0.0;
    vec2 duv = (n * bend * disperse) / winSize;
    vec3 col;
    col.r = textureLod(bg, uv + duv, BLUR_LOD).r;
    col.g = textureLod(bg, uv, BLUR_LOD).g;
    col.b = textureLod(bg, uv - duv, BLUR_LOD).b;

    // 玻璃 tint：整体更透，仅边缘保留一点厚度色
    float tintMix = tintAlpha * (0.75 + 0.25 * t);
    col = mix(col, tintRGB, tintMix);

    // 浅色主题采样到的是接近纯白的底色，边缘再叠白光只会糊成一团白，
    // 背光侧的压暗又会变成一圈灰带 —— 所以浅色下先把卡面轻微压暗偏冷，
    // 让它从背景里"立"起来，再把所有边缘增益统一降权。
    if (light > 0.5) {
        // 浅色底本身已接近纯白，卡面往更亮的白推一点，才能和背景拉开层次；
        // 若是往下压暗，整块就成了用户说的"灰白片"
        col = mix(col, vec3(0.985, 0.992, 1.0), 0.45);
    }
    float gHi = light > 0.5 ? 0.30 : 1.0;
    float gLo = light > 0.5 ? 0.32 : 1.0;

    // 立体光源：太阳方向为基底，鼠标跟随光优先级更高。
    // lightBlend 由 QML 做 360ms 缓动，太阳光 → 鼠标光的切换是丝滑的。
    vec2 sunL = normalize(mix(vec2(-0.6, -0.8), sunDir, sunLevel));
    // 鼠标光点是全窗口共享的：换算到本卡未缩放的局部坐标。
    // 卡片 hover 放大 1.03 时，屏幕坐标要先绕中心反缩放，光斑才会正好落在指针下。
    float safeScale = max(cardScale, 0.001);
    vec2 mouseLocal = center + (mouseScreen - cardPos - center) / safeScale;
    vec2 mvec = mouseLocal - center;
    float mlen = length(mvec);
    // 指针靠近卡片中心时方向不稳定，平滑退回太阳方向，避免高光跳变
    vec2 mouseDir = mlen > 0.001 ? mvec / mlen : sunL;
    float dirW = smoothstep(6.0, 30.0, mlen);
    vec2 mouseL = normalize(mix(sunL, mouseDir, dirW) + vec2(1e-4, 1e-4));
    float blend = clamp(lightBlend, 0.0, 1.0);
    vec2 L = normalize(mix(sunL, mouseL, blend) + vec2(1e-4, 1e-4));
    float lam = dot(n, L);
    float hi = clamp(lam, 0.0, 1.0);
    float lo = clamp(-lam, 0.0, 1.0);
    float lm = light > 0.5 ? 0.75 : 1.0;

    // 16px 宽的主切面：迎光侧提亮、背光侧压暗，只在边缘生效
    float bevelWide = 1.0 - smoothstep(0.0, 16.0, edgeDist);
    col += vec3(0.78, 0.88, 1.0) * bevelWide * hi * 0.18 * lm;
    col *= 1.0 - bevelWide * lo * 0.10 * lm;

    // 6px 内层切面：再叠一层冷白高光，形成玻璃的“厚度分层”
    float bevelInner = 1.0 - smoothstep(0.0, 6.0, edgeDist);
    col += vec3(0.90, 0.96, 1.0) * bevelInner * hi * 0.12 * lm;

    // 外缘 1px 镜面亮线：用真实像素单位的高斯环，而不是硬 smoothstep。
    // 硬边在圆弧上只有 1 个采样点能踩中峰值，转角处亮线就会一格亮一格暗，
    // 看起来像"逐像素的马赛克"；高斯环跨 3 个像素，任何采样位置都能拿到接近的峰值。
    float rim = exp(-pow(max(edgeDist - 0.9, 0.0) / 1.7, 2.0));
    col += vec3(1.0) * rim * (0.07 + 0.16 * hi) * lm;

    // 内侧 4~7px 暗线：玻璃厚底的内阴影，只影响一条细边
    float innerLine = smoothstep(3.0, 4.5, edgeDist) * (1.0 - smoothstep(5.5, 7.5, edgeDist));
    col *= 1.0 - innerLine * lo * 0.06;

    // 左上大面柔光：极淡，给玻璃一点整体起伏
    float sheen = pow(hi, 3.0) * (1.0 - smoothstep(0.0, 46.0, edgeDist));
    col += vec3(0.82, 0.90, 1.0) * sheen * 0.05 * lm;

    // 鼠标跟随高光：只做指针附近的小范围镜面光斑 + 指针侧边缘反光，
    // 避免旧版大范围柔光把整张卡提亮成灰白
    if (hover > 0.001) {
        vec2 md = p - mouseLocal;
        float md2 = dot(md, md);
        float glow = exp(-md2 / 4200.0);   // 柔光半径约 65px
        float spec = exp(-md2 / 300.0);    // 镜面核半径约 17px
        vec2 toMouse = mouseL;
        float side = clamp(dot(n, toMouse), 0.0, 1.0);
        float rimHover = pow(t, 3.0) * side;
        float hk = light > 0.5 ? 0.40 : 1.0;

        col += vec3(0.86, 0.93, 1.0) * glow * hover * 0.07 * hk;
        col += vec3(1.0) * spec * hover * 0.20 * hk * (light > 0.5 ? 0.55 : 1.0);
        col += vec3(0.92, 0.96, 1.0) * rimHover * hover * 0.07 * hk;
    }

    fragColor = vec4(col, alpha * qt_Opacity);
}
