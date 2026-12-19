#version 440

// 桌面小组件专用的"同一套玻璃光照"着色器。
// 直接照搬主应用 glass.frag 里的法线 / 16px 主切面 / 6px 内切面 /
// 1px 高斯镜面线 / 鼠标跟随光斑（柔光 65px + 镜面核 17px + 边缘反光），
// 只做两处删减：不采样背景纹理（小组件背后是桌面，抓屏代价太大），
// 不做法线折射（没有背景就没有可折射的内容）。底色固定为浅色磨砂白。

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

// Qt 6 ShaderEffect 要求：qt_Matrix / qt_Opacity 必须位于 block 最前
layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;      // offset 0
    float qt_Opacity;    // offset 64
    vec2 cardSize;
    float radius;
    float hover;         // 鼠标是否在卡内（0~1，QML 侧做缓动）
    vec2 mouseLocal;     // 鼠标在卡片坐标系里的位置
    vec2 sunDir;
    float lightBlend;    // 0=太阳光，1=鼠标跟随光
};

// 连续曲率圆角（squircle），与 glass.frag 完全一致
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

    float gd = max(length(vec2(dFdx(d), dFdy(d))), 1e-5);
    float dpx = d / gd;

    float alpha = smoothstep(0.75, -0.75, dpx);
    if (alpha < 0.004) discard;

    float e = 1.0;
    float dx = sdShape(p - c + vec2(e, 0.0), c, radius)
             - sdShape(p - c - vec2(e, 0.0), c, radius);
    float dy = sdShape(p - c + vec2(0.0, e), c, radius)
             - sdShape(p - c - vec2(0.0, e), c, radius);
    vec2 n = normalize(vec2(dx, dy) + vec2(1e-5, 1e-5));

    float edgeDist = max(-dpx, 0.0);
    float band = min(min(cardSize.x, cardSize.y) * 0.30, 28.0);
    float t = clamp(1.0 - edgeDist / band, 0.0, 1.0);

    // 浅色磨砂白底
    vec3 col = vec3(0.976, 0.982, 0.996);

    // 浅色下与 glass.frag 一致的增益权重（gHi/gLo/lm）
    float lm = 0.75;

    vec2 sunL = normalize(vec2(-0.6, -0.8));
    float mlen = length(mouseLocal - c);
    vec2 mvec = mlen > 0.001 ? (mouseLocal - c) / mlen : sunL;
    float dirW = smoothstep(6.0, 30.0, mlen);
    vec2 mouseL = normalize(mix(sunL, mvec, dirW) + vec2(1e-4, 1e-4));
    float blend = clamp(lightBlend, 0.0, 1.0);
    vec2 L = normalize(mix(sunL, mouseL, blend) + vec2(1e-4, 1e-4));

    float lam = dot(n, L);
    float hi = clamp(lam, 0.0, 1.0);
    float lo = clamp(-lam, 0.0, 1.0);

    // 16px 宽主切面
    float bevelWide = 1.0 - smoothstep(0.0, 16.0, edgeDist);
    col += vec3(0.78, 0.88, 1.0) * bevelWide * hi * 0.18 * lm;
    col *= 1.0 - bevelWide * lo * 0.10 * lm;

    // 6px 内层切面
    float bevelInner = 1.0 - smoothstep(0.0, 6.0, edgeDist);
    col += vec3(0.90, 0.96, 1.0) * bevelInner * hi * 0.12 * lm;

    // 1px 高斯环镜面亮线
    float rim = exp(-pow(max(edgeDist - 0.9, 0.0) / 1.7, 2.0));
    col += vec3(1.0) * rim * (0.07 + 0.16 * hi) * lm;

    // 内侧 4~7px 暗线
    float innerLine = smoothstep(3.0, 4.5, edgeDist) * (1.0 - smoothstep(5.5, 7.5, edgeDist));
    col *= 1.0 - innerLine * lo * 0.06;

    // 左上大面柔光
    float sheen = pow(hi, 3.0) * (1.0 - smoothstep(0.0, 46.0, edgeDist));
    col += vec3(0.82, 0.90, 1.0) * sheen * 0.05 * lm;

    // 鼠标跟随高光：与 glass.frag 第 162~177 行同一套参数
    if (hover > 0.001) {
        vec2 md = p - mouseLocal;
        float md2 = dot(md, md);
        float glow = exp(-md2 / 4200.0);   // 柔光半径约 65px
        float spec = exp(-md2 / 300.0);    // 镜面核半径约 17px
        float side = clamp(dot(n, mouseL), 0.0, 1.0);
        float rimHover = pow(t, 3.0) * side;
        float hk = 0.40;                   // 浅色底降权，与 glass.frag 一致

        col += vec3(0.86, 0.93, 1.0) * glow * hover * 0.07 * hk;
        col += vec3(1.0) * spec * hover * 0.20 * hk * 0.55;
        col += vec3(0.92, 0.96, 1.0) * rimHover * hover * 0.07 * hk;
    }

    fragColor = vec4(col, alpha * qt_Opacity);
}
