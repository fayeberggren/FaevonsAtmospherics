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
// How much moonlight and skyglow brighten the displayed sky above the natural dark sky, as display colour.
layout(location = 2) out vec3 skyBrightening;

// Moonlight is scattered sunlight, so the moonlit sky has the daylight sky's blue. A light-polluted sky looks a light
// grey to the eye, warmed a little by lamplight.
const vec3 MOONLIT_SKY_COLOR = vec3(0.55, 0.68, 1.0);
const vec3 SKYGLOW_COLOR = vec3(0.96, 0.90, 0.82);
// Display brightness of the moonlit sky at the top of sky_display's range.
const float MOONLIGHT_DISPLAY_GAIN = 0.5;
// Skyglow is seen by its contrast with the sky it brightens (natural and moonlit), rising with log(1 + contrast) as
// the eye's response does, up to a soft limit: a sky half again as bright as the natural sky shows a faint grey cast,
// a village's glow is plain, and a city's approaches a bright grey sky. Under a bright moon the same glow shows less.
const float SKYGLOW_DISPLAY_GAIN = 0.15;
const float SKYGLOW_DISPLAY_LIMIT = 0.55;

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
    float moonDisplay = MOONLIGHT_DISPLAY_GAIN * (sky_display(natural + moon) - sky_display(natural));
    float glowContrast = log(1.0 + glow / (natural + moon));
    float glowDisplay = SKYGLOW_DISPLAY_LIMIT * tanh(SKYGLOW_DISPLAY_GAIN * glowContrast / SKYGLOW_DISPLAY_LIMIT);
    skyBrightening = MOONLIT_SKY_COLOR * moonDisplay + SKYGLOW_COLOR * glowDisplay;
}
