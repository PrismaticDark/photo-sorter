#version 440
layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;
layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    float role;
    vec4 region;
    vec2 stepSize;
};
layout(binding = 1) uniform sampler2D source;
layout(binding = 2) uniform sampler2D backdrop;

void main() {
    vec2 uv = qt_TexCoord0;
    float a = texture(source, uv).a;
    // Feather the glyph mask instead of expanding it with a max filter.
    vec2 d = stepSize;
    float nearMask = texture(source, uv + vec2(d.x,0)).a + texture(source, uv - vec2(d.x,0)).a
                   + texture(source, uv + vec2(0,d.y)).a + texture(source, uv - vec2(0,d.y)).a;
    float farMask = texture(source, uv+d).a + texture(source, uv-d).a
                  + texture(source, uv+vec2(d.x,-d.y)).a + texture(source, uv+vec2(-d.x,d.y)).a;
    if (a + nearMask + farMask == 0.0) { fragColor = vec4(0.0); return; }

    // One vote per stratum on both axes. A moving horizon crosses only one
    // sample at a time. No time history or per-fragment choice of ink.
    const vec3 weights = vec3(.2126,.7152,.0722);
    float bright = 0.0;
    float split = 0.0;
    for (int i=0; i<48; ++i) {
        float t = (float(i)+.5)/48.0;
        vec2 tap = vec2(fract(t*17.0),t);
        vec3 c = texture(backdrop, region.xy + tap*region.zw).rgb;
        float y = sqrt(dot(c*c, weights));
        float vote = smoothstep(.36,.56,y);
        bright += vote;
        split += vote*vote;
    }
    bright /= 48.0;
    // Mixed photographs favour white with a soft shadow around the 50/50
    // boundary. On flat backgrounds keep the normal contrast crossover.
    float mixed = smoothstep(.02,.16,split/48.0-bright*bright);
    float pale = 1.0-smoothstep(mix(.30,.62,mixed),mix(.70,.88,mixed),bright);
    vec3 darkInk = vec3(0.0);
    vec3 lightInk = vec3(1.0);
    if (role == 1.0) {
        darkInk = vec3(.0,.29,.15);
        lightInk = vec3(.14,1,.57);
    } else if (role == 2.0) {
        darkInk = vec3(.61,.0,.065);
        lightInk = vec3(1,.43,.43);
    } else if (role == 3.0) {
        darkInk = vec3(.02,.22,.61);
        lightInk = vec3(.6,.84,1);
    } else if (role == 4.0) {
        darkInk = vec3(.53,.29,.0);
        lightInk = vec3(1,.83,.33);
    }
    vec3 ink = mix(darkInk,lightInk,pale);
    // Local contrast affects only the soft shadow, never the glyph colour.
    float under = dot(texture(backdrop, region.xy + uv*region.zw).rgb, weights);
    float shade = 1.0-smoothstep(.26,.55,dot(ink,weights));
    float risk = mix(smoothstep(.24,.84,under),1.0-smoothstep(.10,.53,under),shade);
    // Mid-transition ink can approach the brightness of a grey photograph.
    float middle = 4.0*pale*(1.0-pale);
    risk = max(risk,middle*(1.0-smoothstep(.05,.35,abs(under-dot(ink,weights)))));
    float blur = (nearMask*2.0 + farMask)/12.0;
    float edge = (1.0-a)*risk*min(.74,blur*1.65);
    fragColor = vec4(ink*a + vec3(.92,.95,1.0)*shade*edge, a+edge)*qt_Opacity;
}
