#version 440
layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

// 柔和投影：只在玻璃本体**外面**画一圈向外衰减的柔光。
//
// 为什么不在本体内部也画：玻璃本体可能是半透明的（Tokens.fill 只有 4.5% alpha），
// 内部投影会把整块玻璃压暗，看起来像「蒙了一层灰」。
//
// 成员顺序必须与 SoftShadow.qml 里 ShaderEffect 的属性声明顺序一致。
layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec2 size;         // 阴影项自身尺寸（px，已含外扩边距）
    vec2 boxSize;      // 玻璃本体尺寸（px）
    float radius;      // 玻璃本体圆角（px）
    vec4 shadowColor;  // 阴影颜色（a = 强度）
    float blur;        // 柔化半径（px）
    float offsetY;     // 垂直偏移（px，向下为正）
};

float sdRoundBox(vec2 p, vec2 b, float r)
{
    vec2 q = abs(p) - b + vec2(r);
    return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

// Qt Quick 传进来的 color 是预乘 alpha 的，还原成直通色再参与混色。
vec3 unpremul(vec4 c)
{
    return c.a > 0.0001 ? clamp(c.rgb / c.a, 0.0, 1.0) : vec3(0.0);
}

void main()
{
    vec2 px = qt_TexCoord0 * size;
    vec2 p = px - size * 0.5 - vec2(0.0, offsetY);

    float d = sdRoundBox(p, boxSize * 0.5, radius);

    // 本体内部（d < 0）不画；从边缘向外按 smoothstep 衰减到 0。
    float outer = 1.0 - smoothstep(0.0, blur, max(d, 0.0));
    float inner = smoothstep(-1.5, 0.0, d);
    float a = outer * outer * inner * shadowColor.a;

    // Qt Quick 期望预乘 alpha。
    fragColor = vec4(unpremul(shadowColor) * a, a) * qt_Opacity;
}
