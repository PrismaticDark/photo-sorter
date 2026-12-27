#version 440
layout(location=0) in vec2 qt_TexCoord0;
layout(location=0) out vec4 fragColor;
layout(std140,binding=0) uniform buf {mat4 qt_Matrix;float qt_Opacity;};
layout(binding=1) uniform sampler2D source;
void main(){
    vec3 linear=exp2(texture(source,qt_TexCoord0).rgb*5.0)-1.0;
    fragColor=vec4(linear,1.0)*qt_Opacity;
}
