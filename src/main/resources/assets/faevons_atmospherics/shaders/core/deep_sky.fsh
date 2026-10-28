#version 330
#extension GL_ARB_separate_shader_objects : require

#include <minecraft:fog.glsl>
#include <minecraft:globals.glsl>
#include <faevons_atmospherics:night_sky.glsl>
#include <faevons_atmospherics:noise.glsl>
#include <faevons_atmospherics:star_image.glsl>

layout(std140) uniform DeepSky {
    vec4 DeepSkyObjects[DEEP_SKY_COUNT * 4];
};

layout(location = 0) in vec2 local;
layout(location = 1) flat in int object;
layout(location = 2) flat in float background;
layout(location = 3) flat in float limit;
layout(location = 4) flat in float transmission;
layout(location = 5) flat in float reach;

layout(location = 0) out vec4 fragColor;

// Kinds, as in SkyCatalogues.Kind.
const int GALAXY = 0;
const int GLOBULAR_CLUSTER = 1;
const int OPEN_CLUSTER = 2;
const int PLANETARY_NEBULA = 3;
const int EMISSION_NEBULA = 4;
const int REFLECTION_NEBULA = 5;
const int SUPERNOVA_REMNANT = 6;
const float FLAG_DUST_LANE = 1.0;

// Every profile below is normalised to the object's total light, and its scale lengths are kept at least about a pixel,
// so an object too small to resolve keeps its catalogued brightness as a point-like glow rather than vanishing or
// aliasing.

// A galaxy: a Sersic n = 4 bulge (effective radius an eighth of the catalogued radius) and an exponential disc (scale
// length 1/3.5 of it), split by the Hubble type's bulge fraction. Edge-on spirals show a dust lane along the major axis;
// face-on spirals, once well resolved, a hint of two arms.
vec3 galaxy(vec2 s, float a, float b, float flux, float bulgeShare, bool lane, float pixel, float seed) {
    float q = max(b / a, 0.05);
    float h = max(a / 3.5, 0.7 * pixel);
    float discRadius = length(vec2(s.x, s.y / q));
    float disc = (1.0 - bulgeShare) * flux / (2.0 * PI * h * h * q) * exp(-discRadius / h);
    float qBulge = max(q, 0.6);
    float re = max(a / 8.0, 0.7 * pixel);
    float rb = max(length(vec2(s.x, s.y / qBulge)), 0.5 * pixel);
    float bulge = bulgeShare * flux / (7.215 * PI * re * re * qBulge) * exp(-7.669 * (pow(rb / re, 0.25) - 1.0));

    // Arms resolve once the galaxy spans a few dozen pixels; their pattern keeps the disc's mean light.
    float resolved = smoothstep(20.0, 60.0, a / pixel) * step(0.5, q) * step(bulgeShare, 0.5);
    if (resolved > 0.0) {
        float phase = atan(s.y / q, s.x) - log(max(discRadius, 0.05 * a) / h) / tan(0.4);
        float arms = pow(0.5 + 0.5 * cos(2.0 * phase + seed), 2.0);
        float clumps = lognormal(turbulence(vec3(s / h * 3.0, seed), 1.0, pixel / h * 3.0, 4), 0.35);
        disc *= mix(1.0, (0.55 + 0.9 * arms) / 0.8875 * clumps, resolved * smoothstep(0.3 * h, h, discRadius));
    }
    float dust = 1.0;
    if (lane) {
        float width = 0.12 * b;
        float blurred = max(width, 0.6 * pixel);
        dust = exp(-1.5 * width / blurred * exp(-0.5 * pow(s.y / blurred, 2.0)) * smoothstep(1.0 * a, 0.6 * a, abs(s.x)));
    }
    return (vec3(1.0, 0.85, 0.70) * bulge + vec3(0.85, 0.90, 1.0) * disc) * dust;
}

// A globular cluster's King profile, core radius a twelfth of the catalogued radius, truncated a little beyond it.
float king(float r, float rc, float rt) {
    float edge = inversesqrt(1.0 + rt * rt / (rc * rc));
    float x = r / rc;
    float value = max(inversesqrt(1.0 + x * x) - edge, 0.0);
    return value * value;
}

// The King profile's integral over the sky, divided by 2 pi rc^2.
float king_total(float rc, float rt) {
    float t = rt * rt / (rc * rc);
    float c = inversesqrt(1.0 + t);
    return 0.5 * (log(1.0 + t) - 4.0 * (1.0 - c) + t / (1.0 + t));
}

// Display light of the cluster's brightest giants once zooming brings them into reach. Five layers of one star per
// cell, each a 0.8 magnitude step fainter on a grid twice as fine, fade in as their cells grow past two pixels. The
// tip of the giant branch lies about 6.5 magnitudes below the cluster's total brightness (M13, M22, 47 Tucanae and
// Omega Centauri range from 6 to 7.6).
float giants(vec2 s, vec2 perPixelX, vec2 perPixelY, float rc, float rt, float magnitude, float limitHere, float pixel,
        float seed) {
    float tip = magnitude + 6.5;
    if (tip - reach > limitHere + 1.0) {
        return 0.0;
    }
    float brightGiants = 40.0 * pow(10.0, -0.4 * (magnitude - 5.8));
    float density = king(length(s), rc, rt) / (2.0 * PI * rc * rc * king_total(rc, rt));
    float light = 0.0;
    float cell = rc;
    for (int layer = 0; layer < 5; layer++) {
        float resolve = smoothstep(1.5, 2.5, cell / pixel);
        if (resolve <= 0.0) {
            break;
        }
        float count = brightGiants * (pow(10.0, 0.28 * float(layer + 1)) - pow(10.0, 0.28 * float(layer)));
        vec2 index = floor(s / cell);
        vec3 h = hash33(vec3(index, seed + float(layer) * 7.0)) * 0.5 + 0.5;
        if (h.x < min(count * density * cell * cell, 0.95)) {
            vec2 star = (index + 0.3 + 0.4 * h.yz) * cell;
            float intensity = star_intensity(tip + 0.8 * (float(layer) + h.y), limitHere, reach);
            vec2 pixels = pixel_offset(vec3(star - s, 0.0), vec3(perPixelX, 0.0), vec3(perPixelY, 0.0));
            float side = star_side(intensity, ScreenSize.y);
            light += resolve * intensity * turned_square_coverage(pixels, side, 1.5707963 * h.z);
        }
        cell *= 0.5;
    }
    return light;
}

// A planetary nebula: a bright ring around a fainter inner disc, teal-green from oxygen emission.
vec3 planetary(vec2 s, float a, float b, float flux, float pixel) {
    float r = length(vec2(s.x, s.y * a / max(b, 1.0e-6)));
    float ringRadius = 0.75 * a;
    float width = max(0.25 * a, 0.6 * pixel);
    float inner = max(0.5 * a, 0.6 * pixel);
    float ring = exp(-0.5 * pow((r - ringRadius) / width, 2.0));
    float fill = 0.25 * exp(-0.5 * pow(r / inner, 2.0));
    float total = 2.0 * PI * (ringRadius * width * 2.5066 + width * width) + 0.25 * 2.0 * PI * inner * inner;
    return vec3(0.55, 1.0, 0.85) * flux * (ring + fill) / (total * b / a);
}

// A diffuse nebula: an elliptical Gaussian glow broken into filaments, keeping its total light.
float nebula(vec2 s, float a, float b, float flux, float pixel, float seed) {
    float sa = max(a / 2.0, 0.6 * pixel);
    float sb = max(b / 2.0, 0.6 * pixel);
    float glow = flux / (2.0 * PI * sa * sb) * exp(-0.5 * (pow(s.x / sa, 2.0) + pow(s.y / sb, 2.0)));
    vec3 p = vec3(s / a * 4.0, seed);
    float smallest = pixel / a * 4.0;
    float filaments = ridges(turbulence(p, 1.0, smallest, 5), 0.35);
    float knots = lognormal(turbulence(p + vec3(3.7, 1.9, 0.0), 1.5, smallest, 5), 0.35);
    return glow * (0.7 + 0.3 * filaments) * knots;
}

void main() {
    vec4 centre = DeepSkyObjects[object * 4];
    vec4 majorAxis = DeepSkyObjects[object * 4 + 1];
    vec4 minorAxis = DeepSkyObjects[object * 4 + 2];
    vec4 data = DeepSkyObjects[object * 4 + 3];
    int kind = int(centre.w + 0.5);
    // Work in degrees, the unit of the stored light.
    vec2 s = degrees(local);
    float a = degrees(majorAxis.w);
    float b = degrees(minorAxis.w);
    vec2 perPixelX = degrees(dFdx(local));
    vec2 perPixelY = degrees(dFdy(local));
    float pixel = max(max(length(perPixelX), length(perPixelY)), 1.0e-8);
    float flux = data.x;
    float seed = data.w;

    vec3 light = vec3(0.0);
    float points = 0.0;
    if (kind == GALAXY) {
        light = galaxy(s, a, b, flux, data.y, data.z >= FLAG_DUST_LANE, pixel, seed);
    } else if (kind == GLOBULAR_CLUSTER) {
        float rc = max(a / 12.0, 0.7 * pixel);
        float rt = 1.2 * a;
        light = vec3(1.0, 0.92, 0.80) * flux * king(length(s), rc, rt) / (2.0 * PI * rc * rc * king_total(rc, rt));
        // The cluster's own glow hides its stars toward the dense core, so they resolve from the outside in. Observers
        // raise the magnification to darken that glow, so only part of it counts.
        float glow = 0.25 * dot(light, LUMA) * sqm_to_luminance(NATURAL_ZENITH_SQM) * transmission;
        float magnitude = -2.5 * log10_of(flux) + 4.12;
        points = giants(s, perPixelX, perPixelY, rc, rt, magnitude, limiting_magnitude_for(background + glow), pixel, seed);
    } else if (kind == OPEN_CLUSTER) {
        // Nearly all of an open cluster's light is in the stars drawn by the star mesh; this is the faint unresolved
        // remainder.
        float sigma = max(a / 2.0, 0.6 * pixel);
        light = vec3(0.90, 0.93, 1.0) * 0.06 * flux / (2.0 * PI * sigma * sigma) * exp(-0.5 * dot(s, s) / (sigma * sigma));
    } else if (kind == PLANETARY_NEBULA) {
        light = planetary(s, a, b, flux, pixel);
    } else {
        vec3 tint = kind == REFLECTION_NEBULA ? vec3(0.55, 0.70, 1.0)
                : kind == SUPERNOVA_REMNANT ? vec3(1.0, 0.78, 0.65)
                : vec3(1.0, 0.45, 0.50);
        light = tint * nebula(s, a, b, flux, pixel, seed);
    }
    vec3 color = glow_display(light * transmission, 0.0, background) + vec3(1.0, 0.95, 0.88) * points * transmission;
    fragColor = vec4(color, 1.0);
}
