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
    vec2 light;
    float hover;
    float press;
    float clarity;
    vec3 captions;
};
layout(binding = 1) uniform sampler2D source;

vec3 backgroundAt(vec2 uv) {
    vec4 texel = texture(source, uv);
    return texel.rgb + base.rgb * (1.0 - texel.a);
}

void main() {
    vec2 p = (qt_TexCoord0 - 0.5) * size;
    float r = body.y * 0.5;
    float stem = max(body.x * 0.5 - r, 0.0);
    vec2 q = p - vec2(clamp(p.x, -stem, stem), 0.0);
    float d = length(q) - r;
    vec2 n = q / max(length(q), 0.001);
    float mask = 1.0 - smoothstep(-0.65, 0.65, d);
    float h = length(q - vec2(0.0, 3.0 - press)) - r;
    float shadow = exp(-0.023 * pow(max(h, 0.0), 2.0)) * mix(0.065, 0.20, dark);
    if (mask <= 0.0) {
        fragColor = vec4(0.0, 0.0, 0.0, shadow * qt_Opacity);
        return;
    }

    // A soft moving source with a tighter reflection on curved surfaces.
    vec2 delta = p + body * 0.5 - light;
    vec2 spot = delta / (vec2(min(75.0, body.x * 0.68), r * 1.28) * (1.0 - 0.18 * press));
    float glint = exp(-dot(spot, spot)) * hover;
    float facing = max(dot(n, (light - body * 0.5) / vec2(max(stem, r), r)), 0.0);
    float reflection = glint * smoothstep(-0.48 * r, 0.0, d) * (0.25 + min(facing, 1.0));
    // Fold a narrow strip of the background back into the curved surface.
    float band = min(10.0, 0.35 * r);
    float edge = clamp(1.0 + d / band, 0.0, 1.0);
    float bend = edge * edge * (0.75 + 0.25 * edge);
    float travel = min(r * 0.70, 16.0) * (1.0 + glint * 0.14 + press * 0.08);
    vec2 uv = 0.5 + (p - n * travel * bend) / body;
    vec3 scene = backgroundAt(uv);
    float contrast = 0.0;
    if (edge > 0.0) {
        // Slightly different optical paths reveal colour only across real detail.
        vec2 spread = n * min(1.25, r * 0.05) * bend / body;
        vec3 redPath = backgroundAt(uv - spread);
        vec3 bluePath = backgroundAt(uv + spread);
        contrast = min(length(redPath - bluePath), 1.0);
        scene = vec3(redPath.r, scene.g, bluePath.b);
    }
    vec3 tint = mix(vec3(0.953, 0.97, 0.995), vec3(0.092, 0.108, 0.14), dark);
    // Dampen text-on-text interference without filtering the photograph.
    float caption = 0.0;
    if (captions.x > 0.0) {
        float y = mod(uv.y * body.y + captions.y, captions.x);
        caption = smoothstep(-3.0, 3.0, y - (captions.x - captions.z));
    }
    // Keep the centre clear. Add contrast only where the controls would disappear.
    float luma = dot(scene, vec3(0.2126, 0.7152, 0.0722));
    float risk = mix(1.0-luma, luma, dark);
    float guard = smoothstep(0.42, 0.95, risk) * 0.46;
    // Use the same optical density across the capsule. Only the UVs bend.
    float density = pow(1.0 - clarity, 1.75);
    float strength = mix(density, 1.0, max(guard, caption * 0.78));
    vec3 glass = scene - vec3(0.068, 0.052, 0.032) * (1.0 - dark);
    glass += vec3(0.058, 0.066, 0.082) * dark;
    vec3 col = mix(glass, tint, strength);
    col = mix(col, vec3(0.88, 0.95, 1.0), glint * 0.14 + reflection * 0.29);
    col += vec3(0.019, 0.035, 0.058) * glint;
    // Two opposing arcs catch the light. A moving pointer shifts their direction.
    vec2 local = clamp((light - body*0.5) / vec2(max(stem, r), r), -1.0, 1.0);
    vec2 key = normalize(vec2(-0.60, -0.80) + local * hover * 0.42);
    float side = dot(n, key);
    float along = p.x / body.x;
    float arc = pow(abs(side), 4.0) * smoothstep(-0.26, 0.32, along * -sign(side));
    float flare = exp(-pow(abs(d + 1.15) / 0.95, 2.0));
    float energy = arc * 0.50 + reflection * 0.66 + contrast * 0.42;
    col = mix(col, vec3(0.95, 0.985, 1.0), flare * min(0.90, energy) * clarity);
    fragColor = vec4(clamp(col, 0.0, 1.0) * mask, mask + (1.0 - mask) * shadow) * qt_Opacity;
}
