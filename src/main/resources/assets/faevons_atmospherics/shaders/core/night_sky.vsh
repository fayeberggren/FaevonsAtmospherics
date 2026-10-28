#version 330
#extension GL_ARB_separate_shader_objects : require

#include <minecraft:fog.glsl>
#include <minecraft:dynamictransforms.glsl>
#include <minecraft:projection.glsl>
#include <faevons_atmospherics:night_sky.glsl>

layout(location = 0) in vec3 Position;

layout(location = 0) out vec3 worldDirection;
// The sky physics is smooth across the sky, so it is evaluated per vertex of the fine dome mesh. Luminance is
// passed as log10, which interpolates evenly between vertices.
layout(location = 1) out float logBackground;
// How much moonlight and skyglow brighten the displayed sky above the natural dark sky.
layout(location = 2) out vec3 skyBrightening;

// Moonlight is scattered sunlight, so the moonlit sky has the daylight sky's blue; skyglow has the colour of
// torchlight.
const vec3 MOONLIT_SKY_COLOR = vec3(0.55, 0.68, 1.0);
const vec3 SKYGLOW_COLOR = vec3(1.0, 0.58, 0.28);

void main() {
    gl_Position = ProjMat * ModelViewMat * vec4(Position, 1.0);
    worldDirection = Position;

    vec3 dir = normalize(Position);
    float natural = natural_sky(dir);
    float clearSky = SkyState.y;
    // Cloud hides the moon, and low cloud reflects skyglow back down.
    float moon = moon_sky(dir) * clearSky * clearSky;
    float glow = skyglow(dir) * (1.0 + 1.2 * (1.0 - clearSky));
    float veil = glare(dir);
    logBackground = log10_of(natural + twilight_sky(dir) + moon + glow + veil);
    // Twilight is left out: vanilla's sky colour already brightens through dusk and dawn. Glare is light scattered
    // inside the eye, veiling everything in view rather than coming from the sky, so it only affects visibility.
    float added = moon + glow;
    vec3 tint = (moon * MOONLIT_SKY_COLOR + glow * SKYGLOW_COLOR) / max(added, 1.0e-12);
    skyBrightening = tint * (sky_display(natural + added) - sky_display(natural));
}
