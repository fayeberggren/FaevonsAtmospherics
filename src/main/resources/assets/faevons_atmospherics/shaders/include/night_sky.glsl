#ifndef FAEVONS_ATMOSPHERICS_NIGHT_SKY_GLSL
#define FAEVONS_ATMOSPHERICS_NIGHT_SKY_GLSL

// Requires <minecraft:fog.glsl> to be included first. MAX_GLARE_LAMPS, SKYGLOW_AZIMUTHS and SKYGLOW_ROWS are defined
// by the pipeline.
//
// Sky brightness is modelled physically as luminance in cd/m^2 (one block is one metre) and converted to and from
// sky quality in V magnitudes per square arcsecond (SQM): L = 108000 * 10^(-0.4 * SQM).

layout(std140) uniform NightSky {
    mat4 CelestialToWorld;
    mat4 CelestialToGalactic;
    vec4 SunDirection;    // xyz: world-space direction to the sun
    vec4 MoonDirection;   // xyz: world-space direction to the moon
    vec4 SkyState;        // x: seconds, wrapping every TIME_WRAP_SECONDS; y: clear sky (1 - rain);
                          // w: night number (in-game day, wrapped)
    vec4 SkyPhysics;      // y: moon phase angle (degrees, 0 at full moon); z: glare lamps in use
    vec4 GlareLamps[MAX_GLARE_LAMPS];  // xyz: position relative to the eye (m); w: luminous flux the eye sees (lm)
    // Artificial skyglow (cd/m^2), computed on the CPU with Garstang's scattering model for a grid of directions:
    // index azimuth + row * SKYGLOW_AZIMUTHS, four values per vec4. Azimuth runs from +x toward +z; row r is at
    // altitude 90 * (r / (SKYGLOW_ROWS - 1))^2 degrees.
    vec4 SkyglowGrid[SKYGLOW_AZIMUTHS * SKYGLOW_ROWS / 4];
};

const float LN10 = 2.302585;
const float PI = 3.14159265;

float log10_of(float x) {
    return log(x) / LN10;
}

float sqm_to_luminance(float sqm) {
    return 108000.0 * exp(-0.4 * LN10 * sqm);
}

float luminance_to_sqm(float luminance) {
    return 12.5843 - 2.5 * log10_of(max(luminance, 1.0e-9));
}

float altitude_degrees(vec3 dir) {
    return degrees(asin(clamp(dir.y, -1.0, 1.0)));
}

// --- Natural sky (Krisciunas & Schaefer 1991) ---

// Zenith brightness of a pristine dark sky.
const float NATURAL_ZENITH_SQM = 21.9;
// V-band extinction, magnitudes per airmass.
const float V_EXTINCTION = 0.172;

// Krisciunas & Schaefer's airmass for sky brightness: X = (1 - 0.96 sin^2 Z)^-1/2.
float ks_airmass(float cosZenith) {
    float c = clamp(cosZenith, 0.0, 1.0);
    return inversesqrt(1.0 - 0.96 * (1.0 - c * c));
}

// Airglow and zodiacal light brighten toward the horizon along longer paths, dimmed by extinction.
float natural_sky(vec3 dir) {
    float airmass = ks_airmass(dir.y);
    return sqm_to_luminance(NATURAL_ZENITH_SQM) * exp(-0.4 * LN10 * V_EXTINCTION * (airmass - 1.0)) * airmass;
}

// --- Twilight ---

// Zenith sky brightness against sun altitude, from Sky Quality Meter measurements through twilight: about 8.5
// mag/arcsec^2 at sunset, 12.5 at the end of civil twilight (-6), 18.3 at the end of nautical twilight (-12), and
// the natural dark sky at the end of astronomical twilight (-18).
float twilight_zenith_sqm(float sunAltitude) {
    float h = clamp(sunAltitude, -18.0, 0.0);
    if (h > -3.0) return mix(10.5, 8.5, (h + 3.0) / 3.0);
    if (h > -6.0) return mix(12.5, 10.5, (h + 6.0) / 3.0);
    if (h > -9.0) return mix(15.5, 12.5, (h + 9.0) / 3.0);
    if (h > -12.0) return mix(18.3, 15.5, (h + 12.0) / 3.0);
    if (h > -15.0) return mix(20.6, 18.3, (h + 15.0) / 3.0);
    return mix(NATURAL_ZENITH_SQM, 20.6, (h + 18.0) / 3.0);
}

// Twilight added to the natural sky. The sky toward the sun is brighter, as if the sun stood up to 4 degrees
// higher, and the anti-solar sky darker, so stars appear there first at dusk and stay longest at dawn.
float twilight_sky(vec3 dir) {
    float sunHeight = altitude_degrees(SunDirection.xyz) + 4.0 * dot(dir, SunDirection.xyz);
    return max(sqm_to_luminance(twilight_zenith_sqm(sunHeight)) - sqm_to_luminance(NATURAL_ZENITH_SQM), 0.0);
}

// --- Moonlight (Krisciunas & Schaefer 1991) ---

float moon_sky(vec3 dir) {
    float moonCosZenith = MoonDirection.y;
    float risen = smoothstep(-0.02, 0.02, moonCosZenith);
    if (risen <= 0.0) {
        return 0.0;
    }
    float phaseAngle = SkyPhysics.y;
    float separation = degrees(acos(clamp(dot(dir, MoonDirection.xyz), -1.0, 1.0)));
    float cosSeparation = cos(radians(separation));
    // Scattering function f(rho): Rayleigh and Mie terms, rho in degrees.
    float scattering = 229086.8 * (1.06 + cosSeparation * cosSeparation) + exp(LN10 * (6.15 - separation / 40.0));
    // Moon's illuminance outside the atmosphere for its phase angle.
    float moonIlluminance = exp(-0.4 * LN10 * (3.84 + 0.026 * phaseAngle + 4.0e-9 * pow(phaseAngle, 4.0)));
    float nanoLamberts = scattering * moonIlluminance
            * exp(-0.4 * LN10 * V_EXTINCTION * ks_airmass(moonCosZenith))
            * (1.0 - exp(-0.4 * LN10 * V_EXTINCTION * ks_airmass(dir.y)));
    // 1 nanolambert = 3.183e-6 cd/m^2.
    return risen * nanoLamberts * 3.183e-6;
}

// --- Artificial skyglow (Garstang 1986 single-scattering model, evaluated on the CPU) ---

float skyglow_cell(int azimuth, int row) {
    int index = (azimuth % SKYGLOW_AZIMUTHS) + row * SKYGLOW_AZIMUTHS;
    return SkyglowGrid[index / 4][index % 4];
}

// A grid row continued past both ends: below the horizon row it stays at the horizon, and past the zenith it runs
// back down the opposite side of the sky.
float skyglow_row_cell(int azimuth, int row) {
    if (row < 0) {
        return skyglow_cell(azimuth, 0);
    }
    if (row >= SKYGLOW_ROWS) {
        return skyglow_cell(azimuth + SKYGLOW_AZIMUTHS / 2, 2 * (SKYGLOW_ROWS - 1) - row);
    }
    return skyglow_cell(azimuth, row);
}

vec4 catmull_rom_weights(float t) {
    float t2 = t * t;
    float t3 = t2 * t;
    return vec4(-0.5 * t3 + t2 - 0.5 * t, 1.5 * t3 - 2.5 * t2 + 1.0, -1.5 * t3 + 2.0 * t2 + 0.5 * t, 0.5 * t3 - 0.5 * t2);
}

// Catmull-Rom lookup of the skyglow grid, smooth in slope across rows, columns and the zenith: a linear lookup leaves
// a crease at every row that the eye sees as a ring in the glow. Below the horizon the horizon row is used.
float skyglow(vec3 dir) {
    float altitude = max(altitude_degrees(dir), 0.0);
    float row = float(SKYGLOW_ROWS - 1) * sqrt(altitude / 90.0);
    float azimuth = atan(dir.z, dir.x) / (2.0 * PI);
    float column = fract(azimuth) * float(SKYGLOW_AZIMUTHS);
    int r0 = min(int(row), SKYGLOW_ROWS - 2);
    int c0 = int(column);
    vec4 rowWeights = catmull_rom_weights(clamp(row - float(r0), 0.0, 1.0));
    vec4 columnWeights = catmull_rom_weights(column - float(c0));
    float glow = 0.0;
    for (int i = 0; i < 4; i++) {
        int r = r0 - 1 + i;
        int c = c0 - 1 + SKYGLOW_AZIMUTHS;
        vec4 cells = vec4(skyglow_row_cell(c, r), skyglow_row_cell(c + 1, r), skyglow_row_cell(c + 2, r), skyglow_row_cell(c + 3, r));
        glow += rowWeights[i] * dot(columnWeights, cells);
    }
    // The cubic can undershoot next to a steep rise.
    return max(glow, 0.0);
}

// --- Glare (Stiles-Holladay) ---

// Veiling luminance from lamps in view: L = 10 * sum(E / theta^2), with E the illuminance a lamp gives at the eye
// (lux, treating it as an isotropic source) and theta its angle from the line of sight in degrees.
float glare(vec3 dir) {
    int count = int(SkyPhysics.z);
    float luminance = 0.0;
    for (int c = 0; c < MAX_GLARE_LAMPS; c++) {
        if (c >= count) {
            break;
        }
        vec4 lamp = GlareLamps[c];
        float distanceSquared = max(dot(lamp.xyz, lamp.xyz), 1.0);
        float illuminance = lamp.w / (4.0 * PI * distanceSquared);
        float theta = max(degrees(acos(clamp(dot(dir, lamp.xyz * inversesqrt(distanceSquared)), -1.0, 1.0))), 1.5);
        luminance += 10.0 * illuminance / (theta * theta);
    }
    return luminance;
}

// --- Visibility ---

// Luminance of the sky background in a direction, as the eye sees it against the stars.
float sky_background(vec3 dir) {
    return natural_sky(dir) + twilight_sky(dir) + moon_sky(dir) + skyglow(dir) + glare(dir);
}

// A fully dark-adapted, experienced observer sees this much fainter than the average observer the conversion
// below describes.
const float OBSERVER_ACUITY = 0.6;

// Naked-eye limiting magnitude from sky brightness, the standard conversion used with Sky Quality Meters:
// NELM = 7.93 - 5 log10(10^(4.316 - SQM / 5) + 1).
float limiting_magnitude_for(float backgroundLuminance) {
    float sqm = luminance_to_sqm(backgroundLuminance);
    return 7.93 - 5.0 * log10_of(exp(LN10 * (4.316 - sqm / 5.0)) + 1.0) + OBSERVER_ACUITY;
}

// Perceived brightness of an extended patch against the sky behind it. It follows the Weber-Fechner law, rising with
// log(1 + contrast), so as the sky brightens a patch loses contrast and fades smoothly into it instead of switching off
// at a threshold, and bright parts outlast faint ones. The patch's luminance is given in units of the natural zenith
// sky's.
float perceived_contrast(float naturalSkyUnits, float backgroundLuminance) {
    return log(1.0 + naturalSkyUnits * sqm_to_luminance(NATURAL_ZENITH_SQM) / backgroundLuminance);
}

// How much of a patch's dark-sky appearance remains against a brighter sky: 1 against the natural sky.
float perceived_fraction(float naturalSkyUnits, float backgroundLuminance, float naturalLuminance) {
    float dark = perceived_contrast(naturalSkyUnits, naturalLuminance);
    return dark > 0.0 ? clamp(perceived_contrast(naturalSkyUnits, backgroundLuminance) / dark, 0.0, 1.0) : 0.0;
}

// Display brightness per unit of perceived contrast for faint glows (the Milky Way, galaxies, nebulae), and how much of
// their colour the dark-adapted eye keeps; 1 would keep a photograph's colours.
const float GLOW_DISPLAY_GAIN = 0.4;
const float GLOW_SATURATION = 0.45;
const vec3 LUMA = vec3(0.2126, 0.7152, 0.0722);

// Display colour of a glow (light in units of the natural sky) against the sky behind it. Very bright glows (cores of
// globular clusters and galaxies) approach GLOW_DISPLAY_LIMIT smoothly instead of clipping to a flat white disc.
const float GLOW_DISPLAY_LIMIT = 1.0;

vec3 glow_display(vec3 light, float backgroundLuminance) {
    float luminance = dot(light, LUMA);
    float perceived = perceived_contrast(luminance, backgroundLuminance);
    vec3 chroma = mix(vec3(1.0), light / max(luminance, 1.0e-6), GLOW_SATURATION);
    float display = GLOW_DISPLAY_LIMIT * tanh(GLOW_DISPLAY_GAIN * perceived / GLOW_DISPLAY_LIMIT);
    return display * chroma;
}

// Display brightness of a magnitude 0 star (a star image covering a whole pixel shows this much there).
const float STAR_GAIN = 2.4;

// Magnification relative to a 70 degree field of view, from the projection's vertical scale, ProjMat[1][1]; 1 for wider
// views.
float zoom_factor(float projectionScaleY) {
    return max(projectionScaleY * tan(radians(35.0)), 1.0);
}

// Zooming in works like looking through optics: they gather more light from each star but cannot brighten an extended
// glow, so stars brighten by 3.5 magnitudes per tenfold magnification relative to a 70 degree field of view (10x50
// binoculars reach about 3.5 magnitudes fainter than the eye, a 5 inch telescope at 70x about 6.5), fainter stars come
// into reach, and resolved stars stand out from the glows they make up. Takes the projection's vertical scale,
// ProjMat[1][1].
float zoom_reach(float projectionScaleY) {
    return 3.5 * log10_of(zoom_factor(projectionScaleY));
}

// Display brightness of a star of the given magnitude against a sky whose naked-eye limiting magnitude is `limit`, as
// seen with the optical gain `reach` (zoom_reach). The eye compresses the magnitude scale (0.16 instead of 0.4 keeps
// the faintest stars above the level an LCD in a lit room crushes to black), and stars fade out smoothly as they
// approach the limit.
float star_intensity(float magnitude, float limit, float reach) {
    float seen = magnitude - reach;
    float contrast = pow(10.0, -0.4 * (seen - limit));
    return STAR_GAIN * pow(10.0, -0.16 * seen) * smoothstep(0.4, 2.5, contrast);
}

// Display brightness for a sky luminance: log-luminance between a pristine sky (black) and about 14 mag/arcsec^2.
float sky_display(float luminance) {
    float black = sqm_to_luminance(22.2);
    float white = sqm_to_luminance(14.0);
    float t = clamp(log10_of(max(luminance, black) / black) / log10_of(white / black), 0.0, 1.0);
    // The eye sees a moonlit or lightly polluted sky as dark grey-blue, so the low end stays dark.
    return pow(t, 1.4);
}

// Atmospheric extinction in magnitudes with Rozenberg's airmass (40 at the horizon).
float extinction_magnitudes(vec3 dir) {
    float up = max(dir.y, 0.0);
    float airmass = 1.0 / (up + 0.025 * exp(-11.0 * up));
    return V_EXTINCTION * (airmass - 1.0);
}

// Vanilla fogs its sky disc (height 16, radius 512) by vertex distance, interpolated across the disc. This gives
// the same fog for any direction, so sky features vanish exactly where the vanilla sky turns into fog colour.
float sky_fog_visibility(vec3 dir) {
    float up = max(dir.y, 1.0e-4);
    float discRadius = 16.0 * sqrt(max(1.0 - up * up, 0.0)) / up;
    float distance = 16.0 + 496.0 * min(discRadius / 512.0, 1.0);
    return 1.0 - linear_fog_value(distance, 0.0, FogSkyEnd) * FogColor.a;
}

#endif
