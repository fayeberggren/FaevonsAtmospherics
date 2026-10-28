#version 330
#extension GL_ARB_separate_shader_objects : require

#include <minecraft:fog.glsl>
#include <minecraft:globals.glsl>
#include <minecraft:dynamictransforms.glsl>
#include <minecraft:projection.glsl>
#include <faevons_atmospherics:night_sky.glsl>

// The Messier and Caldwell objects (DeepSkyObjects.java): four vec4 per object. 0: centre (celestial unit vector) and
// kind; 1: major axis (celestial, across the sky) and semi-major axis (radians); 2: minor axis and semi-minor axis;
// 3: total light (natural-sky units times square degrees), bulge fraction, flags, and a seed.
layout(std140) uniform DeepSky {
    vec4 DeepSkyObjects[DEEP_SKY_COUNT * 4];
};

// Offset from the object's centre along its major and minor axes, in radians.
layout(location = 0) out vec2 local;
layout(location = 1) flat out int object;
layout(location = 2) flat out float background;
layout(location = 3) flat out float limit;
layout(location = 4) flat out float transmission;
layout(location = 5) flat out float reach;

// Open clusters' kind, as in SkyCatalogues.Kind: they are drawn as their stars by the star mesh.
const int OPEN_CLUSTER = 2;

// One quad (two triangles) per object, built from the vertex index alone.
const vec2 CORNERS[6] = vec2[](vec2(-1.0, -1.0), vec2(1.0, -1.0), vec2(1.0, 1.0), vec2(-1.0, -1.0), vec2(1.0, 1.0), vec2(-1.0, 1.0));

void main() {
    object = gl_VertexIndex / 6;
    vec2 corner = CORNERS[gl_VertexIndex % 6];
    vec4 centre = DeepSkyObjects[object * 4];
    vec4 major = DeepSkyObjects[object * 4 + 1];
    vec4 minor = DeepSkyObjects[object * 4 + 2];
    mat3 toWorld = mat3(CelestialToWorld);
    vec3 world = toWorld * centre.xyz;

    // The quad covers the light profile's wings, and at least a few pixels so tiny objects are not lost.
    float pixel = 2.0 / (ProjMat[1][1] * ScreenSize.y);
    vec2 extent = max(2.5 * vec2(major.w, minor.w), vec2(6.0 * pixel));
    local = corner * extent;
    vec3 direction = normalize(world + toWorld * (major.xyz * local.x + minor.xyz * local.y));

    background = sky_background(world);
    limit = limiting_magnitude_for(background);
    reach = zoom_reach(ProjMat[1][1]);
    transmission = exp(-0.4 * LN10 * extinction_magnitudes(world)) * sky_fog_visibility(world) * SkyState.y * SkyState.y;
    if (world.y < -0.05 || int(centre.w + 0.5) == OPEN_CLUSTER) {
        // Every corner lands outside the clip volume.
        gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
        return;
    }
    gl_Position = ProjMat * ModelViewMat * vec4(direction * 100.0, 1.0);
}
