#version 440
layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;
layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec2 size;
    vec2 body;
    vec4 base;
    float dark;
    float lightX;
    float hover;
    float press;
    float legibility;
    vec3 captions;
};
layout(binding = 1) uniform sampler2D source;

void main() {
    vec2 p = (qt_TexCoord0 - 0.5) * size;
    float r = body.y * 0.5;
    float stem = max(body.x * 0.5 - r, 0.0);
    vec2 q = p - vec2(clamp(p.x, -stem, stem), 0.0);
    float d = length(q) - r;
    vec2 n = q / max(length(q), 0.001);
    float mask = 1.0 - smoothstep(-0.65, 0.65, d);
    float h = length(q - vec2(0.0, 3.0 - press)) - r;
    float shadow = exp(-0.023 * pow(max(h, 0.0), 2.0)) * mix(0.115, 0.36, dark);
    if (mask <= 0.0) {
        fragColor = vec4(0.0, 0.0, 0.0, shadow * qt_Opacity);
        return;
    }

    // Single sharp sample. Bend the image only along the curved glass lip.
    float spot = (p.x + body.x * 0.5 - lightX) / 78.0;
    float glint = exp(-spot * spot) * hover;
    float lens = smoothstep(-min(13.0, r * 0.54), 0.0, d);
    vec2 uv = 0.5 + (p - n * lens * (7.0 + glint * 2.0 + press)) / body;
    vec4 texel = texture(source, uv);
    vec3 scene = texel.rgb + base.rgb * (1.0 - texel.a);
    vec3 tint = mix(vec3(0.953, 0.97, 0.995), vec3(0.092, 0.108, 0.14), dark);
    // Dampen text-on-text interference without filtering the photograph.
    float caption = 0.0;
    if (captions.x > 0.0) {
        float y = mod(uv.y * body.y + captions.y, captions.x);
        caption = smoothstep(-3.0, 3.0, y - (captions.x - captions.z));
    }
    float strength = max(legibility, mix(0.60 + 0.10 * dark, 0.955, caption));
    vec3 col = mix(scene, tint, mix(strength, 0.14 + 0.40 * caption, lens));
    float v = p.y / r;
    col += (0.029 + dark * 0.045) * (0.35 - v) + glint * 0.055;
    col -= vec3(0.068, 0.052, 0.032) * lens * (1.0 - dark);
    float facing = dot(n, vec2(-0.53, -0.848));
    float rim = 1.0 - smoothstep(0.0, 1.05, abs(d + 0.95));
    float shine = 0.14 + 0.67 * facing * facing + glint * 0.46;
    float caustic = exp(-abs(d + 3.4) * 0.77) * max(-facing, 0.0);
    col = mix(col, vec3(1.0), clamp(rim * shine + caustic * 0.25 + lens * glint * 0.25, 0.0, 1.0));
    fragColor = vec4(clamp(col, 0.0, 1.0) * mask, mask + (1.0 - mask) * shadow) * qt_Opacity;
}
