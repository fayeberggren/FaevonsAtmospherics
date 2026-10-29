#version 330
#extension GL_ARB_separate_shader_objects : require

#include <faevons_atmospherics:noise.glsl>
#include <faevons_atmospherics:galaxy_map.glsl>
#include <faevons_atmospherics:dark_nebulae.glsl>

// Bakes the named dark clouds (dark_nebulae.glsl) into a texture laid out like the baked Milky Way (galaxy_map.glsl),
// once. The sky shader samples it wherever a texel is no larger than a pixel, which is every normal view, and works the
// clouds out per pixel only when zoomed in past the texture's resolution: per pixel they are the costliest part of the
// sky. Each texel keeps the structure a pixel of its size would, down to four texels, as the sky shader keeps it down to
// four pixels.
//
// Output: rgb is the transmission of the light behind the clouds; a is the optical depth they put in front of stars.

layout(std140) uniform GalaxyBake {
    vec4 BakeSize;   // xy: size of the texture level being baked (texels); z: angular size of a texel at b = 0 (radians)
};

layout(location = 0) out vec4 fragColor;

void main() {
    vec2 uv = gl_FragCoord.xy / BakeSize.xy;
    vec3 dir = galaxy_direction(uv);
    float texel = BakeSize.z * galaxy_texel_scale(asin(clamp(dir.z, -1.0, 1.0)));
    fragColor = dark_nebulae(dir, 4.0 * texel);
}
