#version 440
layout(location=0) in vec2 qt_TexCoord0;
layout(location=0) out vec4 fragColor;
layout(std140,binding=0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec4 curve;
    vec4 tone;
    vec4 style;
    vec4 rect;
    vec4 geom;
    vec4 params;
};
layout(binding=1) uniform sampler2D source;
layout(binding=2) uniform sampler2D atlas;

vec3 plane(vec2 rg,float slice) {
    float n=params.x;
    vec2 offset=vec2(mod(slice,16.0),floor(slice/16.0))*n;
    return texture(atlas,(offset+rg+0.5)/vec2(16.0*n,ceil(n/16.0)*n)).rgb;
}
float mapValue(float v) {
    float x=clamp(v*tone.x*255.0,0.0,255.0);
    if (x<64.0) return mix(curve.x,curve.y,x/64.0);
    if (x<128.0) return mix(curve.y,curve.z,(x-64.0)/64.0);
    if (x<192.0) return mix(curve.z,curve.w,(x-128.0)/64.0);
    return mix(curve.w,tone.y,(x-192.0)/63.0);
}
float lum(vec2 p){return dot(texture(source,p).rgb,vec3(.299,.587,.114));}
void main() {
    vec2 uv=mix(rect.xy,rect.zw,qt_TexCoord0)-0.5;
    uv.x*=geom.x;
    uv=mat2(geom.y,-geom.z,geom.z,geom.y)*uv;
    uv.x/=geom.x;
    if(geom.w>2.5)uv=vec2(-uv.y,uv.x);
    else if(geom.w>1.5)uv=-uv;
    else if(geom.w>0.5)uv=vec2(uv.y,-uv.x);
    uv+=0.5;
    if(any(lessThan(uv,vec2(0.0)))||any(greaterThan(uv,vec2(1.0)))){fragColor=vec4(0,0,0,qt_Opacity);return;}
    vec4 src=texture(source,uv);
    vec3 rgb=src.rgb/max(src.a,0.00001);
    rgb=vec3(mapValue(rgb.r),mapValue(rgb.g),mapValue(rgb.b));
    rgb=clamp((rgb*style.rgb-0.50196)*style.w+0.50196,0.0,1.0);
    rgb=clamp(mix(vec3(dot(rgb,vec3(.299,.587,.114))),rgb,tone.z),0.0,1.0);
    if(params.x>1.0) {
        vec3 c=rgb*(params.x-1.0);
        rgb=mix(plane(c.xy,floor(c.z)),plane(c.xy,ceil(c.z)),fract(c.z));
    }
    if(params.y>0.0) {
        vec2 d=params.zw;
        float sharp=abs(4.0*lum(uv)-lum(uv+d.xy*vec2(1,0))-lum(uv-d.xy*vec2(1,0))-lum(uv+vec2(0,d.y))-lum(uv-vec2(0,d.y)));
        rgb=mix(rgb,vec3(1,.1,.025),smoothstep(.11,.27,sharp));
    }
    fragColor=vec4(rgb*src.a,src.a)*qt_Opacity;
}
