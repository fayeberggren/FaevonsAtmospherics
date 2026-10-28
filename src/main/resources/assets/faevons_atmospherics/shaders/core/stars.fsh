#version 330
#extension GL_ARB_separate_shader_objects : require

layout(location = 0) in vec2 offsetPixels;
layout(location = 1) in vec3 starLight;
layout(location = 2) flat in float side;
layout(location = 3) flat in float turn;

layout(location = 0) out vec4 fragColor;

#include <faevons_atmospherics:star_image.glsl>

// Each star is a tiny turned square; the share of this pixel it covers sets the light here.
void main() {
    fragColor = vec4(starLight * turned_square_coverage(offsetPixels, side, turn), 1.0);
}
