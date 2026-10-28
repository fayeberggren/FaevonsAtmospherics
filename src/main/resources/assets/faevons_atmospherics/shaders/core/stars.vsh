#version 330
#extension GL_ARB_separate_shader_objects : require

#include <minecraft:fog.glsl>
#include <minecraft:globals.glsl>
#include <minecraft:dynamictransforms.glsl>
#include <minecraft:projection.glsl>
#include <faevons_atmospherics:night_sky.glsl>
#include <faevons_atmospherics:star_image.glsl>
#include <faevons_atmospherics:galaxy_map.glsl>

// The baked Milky Way; its dust hides generated faint stars behind dark clouds.
uniform sampler2D GalaxySampler;  // a: optical depth of dust in front of generated stars

layout(location = 0) in vec3 Position;   // unit direction in the celestial frame
layout(location = 1) in vec2 UV0;        // quad corner, -1 to 1; -2 to 2 for generated stars behind the galaxy's dust
layout(location = 2) in vec4 Color;      // rgb: star colour; a: magnitude, MAG_MIN to MAG_MAX

layout(location = 0) out vec2 offsetPixels;
layout(location = 1) out vec3 starLight;
layout(location = 2) flat out float side;
layout(location = 3) flat out float turn;

const float TAU = 6.2831853;

float hash(vec3 p) {
    p = fract(p * vec3(443.897, 441.423, 437.195));
    p += dot(p, p.yzx + 19.19);
    return fract((p.x + p.y) * p.z);
}

// Gentle scintillation: three smooth sines (0.3 to 2.4 Hz) per star, strongest near the horizon where the light
// crosses more air. Frequencies are quantised to the time wrap so the phase never jumps.
float twinkle(vec3 seed, float altitudeSine) {
    vec3 h = vec3(hash(seed), hash(seed + 17.13), hash(seed + 41.7));
    vec3 frequency = floor(vec3(0.30 + 0.40 * h.x, 0.80 + 0.60 * h.y, 1.50 + 0.90 * h.z) * TIME_WRAP_SECONDS) / TIME_WRAP_SECONDS;
    vec3 phase = fract(frequency * SkyState.x + h.yzx);
    float wave = dot(sin(TAU * phase), vec3(0.45, 0.35, 0.20));
    float lowness = 1.0 - clamp(altitudeSine, 0.0, 1.0);
    return 1.0 + mix(0.16, 0.50, lowness * lowness) * wave;
}

void main() {
    vec3 world = mat3(CelestialToWorld) * Position;
    float magnitude = mix(MAG_MIN, MAG_MAX, Color.a);
    vec2 corner = sign(UV0);
    // The Milky Way behind a star brightens its background, and generated stars lie behind part of its dust.
    vec3 galactic = mat3(CelestialToGalactic) * Position;
    vec4 galaxy = textureLod(GalaxySampler, galaxy_uv(galactic), 2.0);
    if (abs(UV0.x) > 1.5) {
        magnitude += 1.086 * galaxy.a;
    }
    float extinction = extinction_magnitudes(world);
    float apparent = magnitude + extinction;
    float glow = dot(galaxy.rgb, LUMA) * sqm_to_luminance(NATURAL_ZENITH_SQM) * exp(-0.4 * LN10 * extinction);
    float limit = limiting_magnitude_for(sky_background(world) + glow);
    float intensity = star_intensity(apparent, limit, zoom_reach(ProjMat[1][1]))
            * SkyState.y * SkyState.y * sky_fog_visibility(world) * twinkle(Position, world.y);

    side = star_side(intensity, ScreenSize.y);
    turn = 1.5707963 * hash(Position + 3.7);
    // The quad reaches a pixel past the turned square, so its edge pixels get their partial coverage.
    float radius = 0.71 * side + 1.0;
    offsetPixels = corner * radius;

    if (intensity < 0.002 || world.y < -0.05) {
        // Every corner of this quad lands outside the clip volume, so it is discarded before rasterising.
        gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
        starLight = vec3(0.0);
        return;
    }

    // Faint stars look white to night vision; colour shows in bright stars. Low stars redden.
    float saturation = mix(0.15, 1.0, smoothstep(4.5, 1.0, magnitude));
    vec3 color = mix(vec3(1.0), Color.rgb, saturation);
    color *= mix(vec3(1.0), vec3(1.0, 0.82, 0.62), clamp(extinction / 3.0, 0.0, 1.0));
    // A star covering a whole pixel shows its full intensity there.
    starLight = color * intensity;

    vec4 centre = ProjMat * ModelViewMat * vec4(world * 100.0, 1.0);
    centre.xy += corner * radius * 2.0 / ScreenSize * centre.w;
    gl_Position = centre;
}
