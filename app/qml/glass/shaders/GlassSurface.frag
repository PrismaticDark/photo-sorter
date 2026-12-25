#version 440
layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

// Qt reserves binding 0 for the uniform block. qt_Matrix must be at offset 0
// and qt_Opacity at offset 64; custom members follow after them.
//
// IMPORTANT: the order of the members below must stay in sync with the
// property order declared on the ShaderEffect in GlassSurface.qml.
//
// Every colour is an unpremultiplied (rgb, a) pair and the alpha channel is
// meaningful: a translucent fill such as Tokens.fill = rgba(0,0,0,0.045)
// must stay translucent instead of collapsing into an opaque black block.
layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec2 size;            // glass size in pixels
    float radius;         // corner radius in pixels
    vec4 tintColor;       // tint colour (a = how much tint is present)
    float tintStrength;   // 0..1 multiplier for the tint
    vec4 rimColor;        // hairline colour (a = how strong the line is)
    float rimIntensity;   // 0..1 multiplier for the hairline
    float specIntensity;
    float refract;        // unused (kept for uniform layout compatibility)
    vec2 pointer;         // unused (kept for uniform layout compatibility)
    float press;          // unused (kept for uniform layout compatibility)
    float hover;          // unused (kept for uniform layout compatibility)
    vec4 flatColor;       // base colour used when no backdrop texture is bound
    float useSource;      // 1 = sample the backdrop, 0 = flat colour only
    vec2 blurRadiusUv;    // blur radius in UV units (x, y)
    int blurTaps;         // samples per side of the blur kernel (1..3)
};

layout(binding = 1) uniform sampler2D source;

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

// Box blur over the backdrop.
//
// The source texture is already cropped to the area right behind the glass
// (see GlassSurface.qml: ShaderEffectSource.sourceRect), so uv 0..1 maps 1:1
// onto that area and needs no further remapping.
// blurTaps per side => (2n+1)^2 taps.
vec3 sampleBlur(vec2 uv)
{
    vec3 acc = vec3(0.0);
    float wsum = 0.0;
    float taps = float(blurTaps);
    vec2 stepv = blurRadiusUv / max(taps, 1.0);

    for (int i = -blurTaps; i <= blurTaps; i++) {
        for (int j = -blurTaps; j <= blurTaps; j++) {
            vec2 cell = vec2(float(i), float(j));
            float w = 1.0 - 0.55 * length(cell) / max(taps, 1.0);
            acc += texture(source, clamp(uv + cell * stepv, vec2(0.0), vec2(1.0))).rgb * w;
            wsum += w;
        }
    }
    return acc / max(wsum, 1e-4);
}

void main()
{
    vec2 uv = qt_TexCoord0;
    vec2 p = (uv - 0.5) * size;

    float d = sdRoundBox(p, size * 0.5, radius);
    // Antialiased coverage of the rounded rectangle.
    float coverage = clamp(0.5 - d, 0.0, 1.0);
    if (coverage <= 0.0)
        discard;

    // ---- 1. base layer --------------------------------------------------
    // 注意：Qt Quick 传给 ShaderEffect 的 color 属性是**预乘 alpha** 的
    // （实测 rgba(1,0,0,0.5) 收到的是 (0.5,0,0,0.5)）。旧版直接当直通色用，
    // 于是所有半透明色都被二次乘 alpha —— 白色玻璃被染成 #CCCCCC，
    // 整个界面的面板 / 按钮看起来都「发灰」。这里统一还原成直通色再混色。
    vec3 flatRgb = unpremul(flatColor);
    vec3 tintRgb = unpremul(tintColor);
    vec3 rimRgb = unpremul(rimColor);

    vec3 col = flatRgb;
    float alpha = flatColor.a;

    if (useSource > 0.5) {
        // Frosted glass: the blurred backdrop shows through, tinted towards
        // the surface colour. No refraction, no chromatic dispersion, no
        // specular hotspot - just a soft blur and a hairline edge.
        vec3 blurred = sampleBlur(uv);
        float tintMix = clamp(tintStrength * mix(1.0, 0.55, useSource), 0.0, 1.0);
        col = mix(blurred, tintRgb, tintMix);
        alpha = 1.0;
    } else {
        // No backdrop: flatColor is the base and the tint is composited over
        // it, so both alphas survive.
        float tintMix = clamp(tintStrength, 0.0, 1.0);
        col = mix(flatRgb, tintRgb, tintMix);
        alpha = max(flatColor.a, tintColor.a * tintMix);
    }

    // ---- 2. hairline ----------------------------------------------------
    // 只在离边缘约 0.2~1.6px 的窄带里画线。
    // 旧版写成 1 - smoothstep(-1.6, -0.2, d)：d < -1.6 时恒为 1，
    // 等于把描边色涂满整块表面（看起来像蒙了一层灰，而不是描边）。
    float band = 1.0 - smoothstep(0.0, 0.9, abs(d + 0.75));
    float rimMix = clamp(band * rimIntensity, 0.0, 1.0);
    col = mix(col, rimRgb, rimMix * rimColor.a);
    alpha = max(alpha, rimMix * rimColor.a);

    alpha = clamp(alpha, 0.0, 1.0) * coverage;

    // Qt Quick expects premultiplied alpha.
    fragColor = vec4(clamp(col, 0.0, 1.0) * alpha, alpha) * qt_Opacity;
}
