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
// Shape flags, as in tools/build_sky_catalogues.py.
const int FLAG_DUST_LANE = 1;
const int FLAG_RING = 2;
const int FLAG_HOURGLASS = 4;
const int FLAG_EYES = 8;
const int FLAG_SHELL = 16;

const vec3 OXYGEN_COLOR = vec3(0.55, 1.0, 0.85);
const vec3 HYDROGEN_COLOR = vec3(1.0, 0.45, 0.50);

// Every profile below is normalised to the object's total light, and its scale lengths are kept at least about a pixel,
// so an object too small to resolve keeps its catalogued brightness as a point-like glow rather than vanishing or
// aliasing.

// A galaxy: a Sersic n = 4 bulge (effective radius an eighth of the catalogued radius) and an exponential disc (scale
// length 1/3.5 of it), split by the Hubble type's bulge fraction. Once a spiral spans a few dozen pixels its disc
// resolves into two wandering arms that hold most of its light, in clumpy star clouds with pink star-forming knots and
// dust along their inner edges. Edge-on spirals, and a few famous galaxies flagged for it, show a dust lane along the
// major axis, a little toward the near side.
vec3 galaxy(vec2 s, float a, float b, float flux, float bulgeShare, bool lane, float pixel, float seed) {
    float q = max(b / a, 0.05);
    float h = max(a / 3.5, 0.7 * pixel);
    vec2 face = vec2(s.x, s.y / q);
    float discRadius = length(face);
    float disc = (1.0 - bulgeShare) * flux / (2.0 * PI * h * h * q) * exp(-discRadius / h);
    float qBulge = max(q, 0.6);
    float re = max(a / 8.0, 0.7 * pixel);
    float rb = max(length(vec2(s.x, s.y / qBulge)), 0.5 * pixel);
    float bulge = bulgeShare * flux / (7.215 * PI * re * re * qBulge) * exp(-7.669 * (pow(rb / re, 0.25) - 1.0));

    vec3 knots = vec3(0.0);
    float tau = 0.0;
    float resolved = lane ? 0.0 : smoothstep(20.0, 60.0, a / pixel) * step(0.45, q) * step(bulgeShare, 0.5);
    if (resolved > 0.0) {
        vec3 p = vec3(face / h, seed);
        float wander = 0.3 * turbulence(p * 0.8, 1.0, pixel / h * 0.8, 2).x;
        float phase = atan(face.y, face.x) - log(max(discRadius, 0.05 * a) / h) / tan(0.4) + wander;
        // pow(wave, 3) averages 0.3125, so 0.3 + 2.24 of it keeps the disc's mean light.
        float arms = pow(0.5 + 0.5 * cos(2.0 * phase + seed), 3.0);
        float clumps = lognormal(turbulence_with_gain(p * 4.0, 1.0, pixel / h * 4.0, 5, 0.7), 0.3);
        float inside = resolved * smoothstep(0.3 * h, h, discRadius);
        disc *= mix(1.0, (0.3 + 2.24 * arms) * clumps, inside);
        float hii = smoothstep(2.2, 3.5, lognormal(turbulence(p * 8.0 + 5.0, 1.0, pixel / h * 8.0, 4), 0.9));
        knots = HYDROGEN_COLOR * 0.8 * disc * hii * arms * inside;
        float leading = pow(0.5 + 0.5 * cos(2.0 * phase + seed + 0.9), 6.0);
        tau += 0.8 * leading * inside * smoothstep(3.5 * h, 1.5 * h, discRadius);
    }
    if (lane) {
        float width = 0.12 * b;
        float blurred = max(width, 0.6 * pixel);
        float mottling = lognormal(turbulence(vec3(s / b * 6.0, seed + 3.0), 1.0, pixel / b * 6.0, 5), 0.35);
        tau += 1.5 * width / blurred * exp(-0.5 * pow((s.y + 0.06 * b) / blurred, 2.0)) * mottling
                * smoothstep(1.0 * a, 0.6 * a, abs(s.x));
    }
    return (vec3(1.0, 0.85, 0.70) * bulge + vec3(0.85, 0.90, 1.0) * disc + knots) * exp(-tau);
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

// The cluster's brightest giants, in five layers of one star per cell, each a 0.8 magnitude step fainter on a grid
// twice as fine, that fade in as their cells grow past two pixels. The tip of the giant branch lies about 6.5
// magnitudes below the cluster's total brightness (M13, M22, 47 Tucanae and Omega Centauri range from 6 to 7.6).
const int GIANT_LAYERS = 5;
const float GIANT_TIP_BELOW_TOTAL = 6.5;
const float GIANT_LAYER_STEP = 0.8;

// Share of the cluster's glow its resolved stars take. Each layer that resolves and could be seen against the sky
// takes a fifth of it, standing for its stars and the fainter ones the view now separates, so a well-zoomed cluster is a ball
// of stars around a small bright core, as photographs show.
float resolved_share(float rc, float magnitude, float skyLimit, float pixel) {
    float taken = 0.0;
    float cell = rc;
    for (int layer = 0; layer < GIANT_LAYERS; layer++) {
        float resolve = smoothstep(1.5, 2.5, cell / pixel);
        float seen = magnitude + GIANT_TIP_BELOW_TOTAL + GIANT_LAYER_STEP * (float(layer) + 0.5) - reach;
        taken += 0.19 * resolve * smoothstep(0.4, 2.5, exp(-0.4 * LN10 * (seen - skyLimit)));
        cell *= 0.5;
    }
    return taken;
}

// Display light of the giants once zooming brings them into reach, seen against the sky and the cluster's remaining
// glow (limitHere).
float giants(vec2 s, vec2 perPixelX, vec2 perPixelY, float rc, float rt, float magnitude, float limitHere, float pixel,
        float seed) {
    float tip = magnitude + GIANT_TIP_BELOW_TOTAL;
    if (tip - reach > limitHere + 1.0) {
        return 0.0;
    }
    float brightGiants = 40.0 * pow(10.0, -0.4 * (magnitude - 5.8));
    float density = king(length(s), rc, rt) / (2.0 * PI * rc * rc * king_total(rc, rt));
    float light = 0.0;
    float cell = rc;
    for (int layer = 0; layer < GIANT_LAYERS; layer++) {
        float resolve = smoothstep(1.5, 2.5, cell / pixel);
        if (resolve <= 0.0) {
            break;
        }
        float count = brightGiants * (pow(10.0, 0.28 * float(layer + 1)) - pow(10.0, 0.28 * float(layer)));
        vec2 index = floor(s / cell);
        vec3 h = hash33(vec3(index, seed + float(layer) * 7.0)) * 0.5 + 0.5;
        if (h.x < min(count * density * cell * cell, 0.95)) {
            vec2 star = (index + 0.3 + 0.4 * h.yz) * cell;
            float intensity = star_intensity(tip + GIANT_LAYER_STEP * (float(layer) + h.y), limitHere, reach);
            vec2 pixels = pixel_offset(vec3(star - s, 0.0), vec3(perPixelX, 0.0), vec3(perPixelY, 0.0));
            float side = star_side(intensity, ScreenSize.y);
            light += resolve * intensity * turned_square_coverage(pixels, side, 1.5707963 * h.z);
        }
        cell *= 0.5;
    }
    return light;
}

// A planetary nebula, teal-green with oxygen light and pinker toward its edge: a filled ellipse brightening toward its
// rim, or by its flags a bright ring around a faint inner disc (the Ring and Helix), a teal hourglass across its minor
// axis inside fainter, redder ears (the Dumbbell), or a disc with two dark eyes along its major axis (the Owl). Each keeps its
// total light, and one too small to resolve stays a point-like glow.
vec3 planetary(vec2 s, float a, float b, float flux, int flags, float pixel, float seed) {
    float ae = max(a, 0.6 * pixel);
    float be = max(b, 0.6 * pixel);
    vec2 u = s / vec2(ae, be);
    float r = length(u);
    float soft = max(0.08, pixel / be);
    float edge = 1.0 - smoothstep(1.0 - soft, 1.0 + soft, r);
    float profile;
    float mean;
    float hourglass = 1.0;
    if ((flags & FLAG_RING) != 0) {
        profile = exp(-0.5 * pow((r - 0.75) / max(0.2, soft), 2.0)) + 0.12 * exp(-0.5 * pow(r / 0.5, 2.0));
        mean = 0.58;
    } else if ((flags & FLAG_HOURGLASS) != 0) {
        float across = abs(u.y) / max(r, 1.0e-4);
        hourglass = smoothstep(0.4, 0.85, across) * smoothstep(1.0, 0.75, r) + exp(-6.0 * r * r);
        profile = (0.12 + 1.1 * hourglass) * edge;
        mean = 0.45;
    } else {
        profile = (0.6 + 0.4 * smoothstep(0.5, 0.95, r)) * edge;
        mean = 0.7;
        if ((flags & FLAG_EYES) != 0) {
            vec2 eye = vec2(abs(u.x) - 0.3, u.y);
            profile *= 1.0 - 0.65 * exp(-0.5 * dot(eye, eye) / (0.17 * 0.17));
            mean = 0.64;
        }
    }
    // Soft internal clouds once resolved.
    float clouds = lognormal(turbulence(vec3(u * 3.0, seed), 1.0, pixel / ae * 3.0, 5), 0.25);
    vec3 color = mix(OXYGEN_COLOR, mix(OXYGEN_COLOR, HYDROGEN_COLOR, 0.5), smoothstep(0.6, 1.0, r));
    color = mix(HYDROGEN_COLOR, color, clamp(hourglass, 0.0, 1.0));
    return color * flux * profile * clouds / (PI * ae * be * mean);
}

// A diffuse nebula of the given colour: an elliptical glow with a ragged edge, its gas in soft clouds and knots down to
// the pixel; or, by its flag, a shell brightest along one side, braided with filaments that run along it (the
// Crescent). A supernova remnant is a smooth bluish-white inner glow wrapped in a network of thin red filaments (the
// Crab). Each keeps its total light.
vec3 nebula(vec2 s, float a, float b, float flux, int kind, int flags, vec3 tint, float pixel, float seed) {
    float sa = max(a, 0.6 * pixel);
    float sb = max(b, 0.6 * pixel);
    vec2 u = s / vec2(sa, sb);
    vec3 p = vec3(u * 3.0, seed);
    float smallest = pixel / sa * 3.0;
    float r = length(u) * exp(0.12 * turbulence(p * 0.7 + 4.1, 1.0, smallest * 0.7, 4).x);
    float clouds = lognormal(turbulence_with_gain(p, 1.0, smallest, 8, 0.55), 0.5);
    float profile;
    float mean;
    if ((flags & FLAG_SHELL) != 0) {
        float side = 0.12 + 0.88 * pow(0.5 + 0.5 * dot(normalize(u + 1.0e-4), vec2(cos(seed), sin(seed))), 2.5);
        float rim = exp(-0.5 * pow((r - 0.8) / 0.1, 2.0));
        vec3 alongRim = vec3(normalize(u + 1.0e-4) * 1.5, r * 14.0);
        float strands = lognormal(turbulence(alongRim, 1.0, smallest / 3.0 * 14.0, 6), 0.6);
        profile = (rim * side * strands + 0.1 * smoothstep(0.85, 0.5, r)) * clouds;
        mean = 0.2;
    } else if (kind == SUPERNOVA_REMNANT) {
        float filaments = ridges(turbulence(p * 2.0 + 2.2, 1.0, smallest * 2.0, 5), 0.2) * smoothstep(1.05, 0.5, r);
        float inner = exp(-2.0 * r * r) * smoothstep(1.1, 0.9, r);
        return flux * (vec3(0.85, 0.9, 1.0) * 0.6 * inner + HYDROGEN_COLOR * 0.18 * filaments) / (PI * sa * sb * 0.38);
    } else {
        profile = exp(-2.0 * r * r) * clouds;
        mean = 0.43;
    }
    return tint * flux * profile / (PI * sa * sb * mean);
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

    int flags = int(data.z + 0.5);

    vec3 light = vec3(0.0);
    float points = 0.0;
    if (kind == GALAXY) {
        light = galaxy(s, a, b, flux, data.y, (flags & FLAG_DUST_LANE) != 0, pixel, seed);
    } else if (kind == GLOBULAR_CLUSTER) {
        float rc = max(a / 12.0, 0.7 * pixel);
        float rt = 1.2 * a;
        light = vec3(1.0, 0.92, 0.80) * flux * king(length(s), rc, rt) / (2.0 * PI * rc * rc * king_total(rc, rt));
        // The resolved stars' light leaves the glow. What remains hides the stars toward the dense core, so they
        // resolve from the outside in; observers raise the magnification to darken that glow, so only part of it counts.
        float magnitude = -2.5 * log10_of(flux) + 4.12;
        light *= 1.0 - resolved_share(rc, magnitude, limit, pixel);
        float glow = 0.25 * dot(light, LUMA) * sqm_to_luminance(NATURAL_ZENITH_SQM) * transmission;
        points = giants(s, perPixelX, perPixelY, rc, rt, magnitude, limiting_magnitude_for(background + glow), pixel, seed);
    } else if (kind == PLANETARY_NEBULA) {
        light = planetary(s, a, b, flux, flags, pixel, seed);
    } else {
        vec3 tint = kind == REFLECTION_NEBULA ? vec3(0.55, 0.70, 1.0) : HYDROGEN_COLOR;
        light = nebula(s, a, b, flux, kind, flags, tint, pixel, seed);
    }
    vec3 color = glow_display(light * transmission, 0.0, background) + vec3(1.0, 0.95, 0.88) * points * transmission;
    fragColor = vec4(color, 1.0);
}
