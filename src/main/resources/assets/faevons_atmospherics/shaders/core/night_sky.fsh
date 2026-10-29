#version 330
#extension GL_ARB_separate_shader_objects : require

#include <minecraft:fog.glsl>
#include <minecraft:globals.glsl>
#include <minecraft:projection.glsl>
#include <faevons_atmospherics:night_sky.glsl>
#include <faevons_atmospherics:noise.glsl>
#include <faevons_atmospherics:galaxy_map.glsl>
#include <faevons_atmospherics:dark_nebulae.glsl>
#include <faevons_atmospherics:bright_nebulae.glsl>
#include <faevons_atmospherics:magellanic_clouds.glsl>
#include <faevons_atmospherics:star_image.glsl>

// The Milky Way baked by galaxy_bake.fsh: light in units of the natural zenith sky, and the optical depth of dust in front
// of the generated faint stars.
uniform sampler2D GalaxySampler;
// The named dark clouds baked by dark_nebula_bake.fsh in the same layout: transmission (rgb) and optical depth (a).
uniform sampler2D DarkNebulaSampler;

layout(location = 0) in vec3 worldDirection;
layout(location = 1) in float logBackground;
layout(location = 2) in vec3 skyBrightening;

layout(location = 0) out vec4 fragColor;

// The natural sky's measured brightness (21.9 mag/arcsec^2) already includes the integrated starlight away from the band
// (from a sixth of the natural sky at the poles to a third or more near the plane), so only the Milky Way's light above
// that is added.
const float STARLIGHT_FLOOR = 0.4;
// Share of the Milky Way's stars that lie in front of the nearby dark clouds.
const float FOREGROUND_STARS = 0.25;
const vec3 AIRGLOW_COLOR = vec3(0.45, 1.0, 0.55);

// --- The baked Milky Way ---

// The baked texture magnified with a cubic B-spline, from four bilinear taps, so its texels never show as diamonds or
// blotches when zoomed in; minified, the mip level alone filters it.
vec4 galaxy_sample(vec2 uv, float lod) {
    if (lod > 0.0) {
        return textureLod(GalaxySampler, uv, lod);
    }
    vec2 size = vec2(textureSize(GalaxySampler, 0));
    vec2 texel = uv * size - 0.5;
    vec2 f = fract(texel);
    vec2 base = floor(texel);
    // B-spline weights, paired into two bilinear taps per axis.
    vec2 w0 = (1.0 - f) * (1.0 - f) * (1.0 - f) / 6.0;
    vec2 w1 = (4.0 - 6.0 * f * f + 3.0 * f * f * f) / 6.0;
    vec2 w3 = f * f * f / 6.0;
    vec2 w2 = 1.0 - w0 - w1 - w3;
    vec2 s0 = w0 + w1;
    vec2 s1 = w2 + w3;
    vec2 t0 = (base - 0.5 + w1 / s0) / size;
    vec2 t1 = (base + 1.5 + w3 / s1) / size;
    return s0.y * (s0.x * textureLod(GalaxySampler, vec2(t0.x, t0.y), 0.0) + s1.x * textureLod(GalaxySampler, vec2(t1.x, t0.y), 0.0))
            + s1.y * (s0.x * textureLod(GalaxySampler, vec2(t0.x, t1.y), 0.0) + s1.x * textureLod(GalaxySampler, vec2(t1.x, t1.y), 0.0));
}

// --- Andromeda and Triangulum ---

// Andromeda (M31) from its measured light profile, in units of the natural sky: a Sersic bulge (n 2.2, effective radius
// 4.4') and an exponential disc (scale length 23', 5.3 kpc) inclined 77 degrees, totalling V 3.4. Dust lanes cross the
// near (north-west) side; young star clouds gather along a ring at 10 kpc, with the bright cloud NGC 206. At normal
// zoom these average out, as they do to the eye, and they resolve as the view zooms in. Its companions: M32, small and
// compact, and M110, faint and elongated.
vec3 andromeda(vec3 g, float pixelAngle) {
    vec3 centre = galactic_direction(121.17, -21.57);
    if (dot(g, centre) < cos(radians(2.4))) {
        return vec3(0.0);
    }
    float pixel = degrees(pixelAngle);
    vec2 s = sky_offset(g, centre, 53.0);
    // Face-on coordinates of the disc, in degrees.
    vec2 face = vec2(s.x, s.y / 0.225);
    float radius = length(face);
    float disc = 4.0 * exp(-length(vec2(s.x, s.y / 0.3)) / 0.39) * smoothstep(1.9, 1.4, radius);
    float rb = max(length(vec2(s.x, s.y / 0.75)), 0.5 * pixel);
    float bulge = 12.0 * exp(-4.07 * (pow(rb / 0.073, 1.0 / 2.2) - 1.0));

    // Young star clouds along the 10 kpc ring and fainter in the outer disc, bluer and clumpy down to the pixel, with
    // pink star-forming knots among them, and the bright star cloud NGC 206.
    float ringProfile = exp(-0.5 * pow((radius - 0.73) / 0.12, 2.0)) + 0.4 * exp(-0.5 * pow((radius - 1.15) / 0.15, 2.0));
    vec3 q = g * 2000.0;
    float clumps = lognormal(turbulence_with_gain(q, 1.0, pixelAngle * 2000.0, 8, 0.65), 0.7);
    float knots = smoothstep(2.5, 4.0, lognormal(turbulence(q * 3.0 + vec3(5.1, 2.2, 7.3), 1.0, pixelAngle * 6000.0, 5), 0.9));
    float ngc206Distance = degrees(length(g - galactic_direction(120.70, -22.09)));
    float ngc206 = exp(-0.5 * pow(ngc206Distance / max(0.02, pixel), 2.0)) * mix(1.0, clumps, 0.5);
    vec3 young = vec3(0.78, 0.86, 1.0) * (0.5 * ringProfile * disc * clumps + 0.35 * ngc206)
            + vec3(1.0, 0.5, 0.6) * 0.6 * ringProfile * disc * knots;

    // Dust lanes: two tightly wound arms (7 degree pitch) about 400 pc wide whose course wanders, whose width varies and
    // which break up into fragments along them, as M31's lanes do, over a fainter mottling of dust across the disc. They
    // are averaged over the pixel, so they only show once resolved.
    float pitch = radians(7.0);
    float angle = atan(face.y, face.x);
    float wander = 0.35 * turbulence(q * 0.1 + vec3(8.8, 1.1, 4.0), 1.0, pixelAngle * 200.0, 6).x;
    float phase = angle - log(max(radius, 0.05) / 0.5) / tan(pitch) + wander;
    float laneWidth = 0.03 * exp(0.45 * turbulence(q * 0.2 + vec3(1.4, 6.6, 2.0), 1.0, pixelAngle * 400.0, 5).x);
    float blurred = max(laneWidth, pixel / 0.225);
    float lanes = 0.0;
    for (int k = 0; k < 2; k++) {
        float p = phase - float(k) * PI;
        p -= 2.0 * PI * floor((p + PI) / (2.0 * PI));
        float across = radius * abs(p) * sin(pitch);
        lanes += exp(-0.5 * pow(across / blurred, 2.0)) * laneWidth / blurred;
    }
    float fragments = smoothstep(-1.2, 0.8, turbulence(q * 0.6 + vec3(3.3, 8.1, 2.2), 1.0, pixelAngle * 1200.0, 6).x);
    float mottling = 0.12 * lognormal(turbulence(q * 0.8 + vec3(7.7, 0.4, 5.5), 1.0, pixelAngle * 1600.0, 6), 0.8);
    // The near (north-west) side's lanes hide the bulge light behind them; on the far side they barely show.
    float near = mix(0.15, 1.0, smoothstep(-0.05, 0.05, s.y));
    float tau = (0.7 * lanes * fragments + mottling) * near * smoothstep(0.15, 0.3, radius) * smoothstep(1.3, 0.9, radius);

    vec3 warm = vec3(1.0, 0.85, 0.68);
    vec3 cool = vec3(0.82, 0.88, 1.0);
    vec3 light = (warm * bulge + cool * disc + young) * exp(-tau * REDDENING);

    // M32: V 8.1 within about half an arcminute. M110: V 8.1 spread over 22' x 11'. Total light is kept when the view
    // cannot resolve them.
    float m32Sigma = max(0.008, 0.6 * pixel);
    float m32 = 0.0256 / (2.0 * PI * m32Sigma * m32Sigma)
            * exp(-0.5 * pow(degrees(length(g - galactic_direction(121.15, -21.98))) / m32Sigma, 2.0));
    vec2 m110Offset = sky_offset(g, galactic_direction(120.72, -21.14), -82.6);
    float m110 = 2.26 * exp(-length(vec2(m110Offset.x, m110Offset.y / 0.5)) / 0.06);
    return light + warm * (m32 + m110);
}

// Triangulum (M33): V 5.7, an exponential disc (scale length 9') inclined 54 degrees with a small bright nucleus; two
// loose main arms and fainter flocculent ones, in clumpy star clouds down to the pixel, threaded with fine dust and
// strewn with pink star-forming knots, the giant NGC 604 the brightest of them.
vec3 triangulum(vec3 g, float pixelAngle) {
    vec3 centre = galactic_direction(133.61, -31.33);
    if (dot(g, centre) < cos(radians(0.9))) {
        return vec3(0.0);
    }
    float pixel = degrees(pixelAngle);
    vec2 s = sky_offset(g, centre, 78.1);
    vec2 face = vec2(s.x, s.y / 0.59);
    float radius = length(face);
    float disc = 2.7 * exp(-radius / 0.15) * smoothstep(0.8, 0.6, radius);
    float nucleus = 4.0 * exp(-0.5 * pow(radius / max(0.006, 0.6 * pixel), 2.0));
    float pitch = radians(30.0);
    float angle = atan(face.y, face.x);
    float phase = angle - log(max(radius, 0.01) / 0.1) / tan(pitch);
    vec3 q = g * 1500.0;
    float wander = 0.5 * turbulence(q * 0.3 + vec3(2.7, 5.5, 1.3), 1.0, pixelAngle * 450.0, 4).x;
    float arms = pow(0.5 + 0.5 * cos(2.0 * phase + wander), 2.0);
    float flocculent = 0.5 + 0.5 * cos(3.0 * (angle - log(max(radius, 0.01) / 0.1) / tan(radians(40.0))) + 2.0 * wander);
    // Star clouds are small: their clumping grows toward fine scales rather than in broad blotches.
    float clumps = lognormal(turbulence_with_gain(q * 4.0, 1.0, pixelAngle * 6000.0, 6, 0.85), 0.45);
    float structure = mix(1.0, (0.3 + 1.3 * arms + 0.3 * flocculent) * clumps, smoothstep(0.02, 0.1, radius));
    float knots = smoothstep(2.0, 3.5, lognormal(turbulence(q * 3.0 + vec3(8.2, 3.3, 0.6), 1.0, pixelAngle * 4500.0, 5), 0.9))
            * (0.2 + arms) * smoothstep(0.04, 0.1, radius);
    float dust = 0.25 * smoothstep(0.3, 1.6, turbulence(q * 1.5 + vec3(4.1, 9.0, 2.6), 1.0, pixelAngle * 2250.0, 6).x)
            * smoothstep(0.5, 0.2, radius);
    float ngc604Distance = degrees(length(g - galactic_direction(133.755, -31.179)));
    float ngc604 = 8.0 * exp(-0.5 * pow(ngc604Distance / max(0.006, pixel), 2.0)) * mix(1.0, clumps, 0.6);
    vec3 light = vec3(0.82, 0.88, 1.0) * (disc * structure + nucleus)
            + vec3(1.0, 0.5, 0.6) * ((0.4 + 2.0 * disc) * knots + ngc604);
    return light * exp(-dust * REDDENING);
}

// --- The Milky Way's stars ---

// The Milky Way's light is the light of its stars, so as much of it as the view resolves is drawn as stars rather than as
// a smooth glow. On each of eight grids fixed to the sky (equal-area cells in longitude and the sine of latitude, from 0.4
// degrees down to 0.003, each half the last), most cells hold one star placed anywhere in the cell, and each grid fine
// enough to resolve (cells about 2.5 pixels across or more) carries a share of the light, the finer grids more, as faint
// stars hold most of it: about a tenth at a normal field of view, three quarters at 3 degrees and nearly all at half a
// degree, so zoomed views show the Milky Way as the star field it is rather than a haze. Star brightness is spread
// log-normally, many faint and few bright, and each star is turned and tinted at random. The glow keeps the light of the
// grids too fine to resolve, so zooming in turns more of it into stars while the total light stays the same. Zooming
// brightens a star's image by the optics' gain (zoom_reach), as it does the catalogued stars, rather than by how much
// smaller a pixel has become, so the finer grids' stars stay faint and the coarse ones stand out. A star's image is
// smaller than half a cell, so only the four cells nearest the pixel can reach it. Returns the share of the light the
// stars took (x) and the stars' light falling on this pixel, relative to the light, with its colour (yzw).
vec4 galaxy_stars(vec3 g, vec3 perPixelX, vec3 perPixelY) {
    const int GRIDS = 8;
    const float GRID_SHARE[GRIDS] = float[](0.05, 0.07, 0.10, 0.13, 0.18, 0.22, 0.13, 0.09);
    const float OCCUPANCY = 0.6;
    // Spread of the logarithm of star brightness.
    const float SPREAD = 1.0;
    // Cells around the sky on the coarsest grid: 0.4 degrees.
    const float CELLS_AROUND = 900.0;
    float pixelSolidAngle = max(length(cross(perPixelX, perPixelY)), 1.0e-14);
    float pixel = sqrt(pixelSolidAngle);
    // A pixel's solid angle at the unzoomed field of view, over which the optics spread each star's gathered light.
    float zoom = zoom_factor(ProjMat[1][1]);
    float gathered = exp(0.4 * LN10 * zoom_reach(ProjMat[1][1])) / (pixelSolidAngle * zoom * zoom);
    float side = star_side(0.0, ScreenSize.y);
    float longitude = atan(g.y, g.x);
    float taken = 0.0;
    vec3 stars = vec3(0.0);
    float around = CELLS_AROUND;
    for (int k = 0; k < GRIDS; k++) {
        float cell = 2.0 * PI / around;
        float cellPixels = cell / pixel;
        float resolve = smoothstep(1.8, 3.0, cellPixels);
        if (resolve <= 0.0) {
            break;
        }
        float share = GRID_SHARE[k] * resolve;
        taken += share;
        vec2 position = vec2(longitude, g.z) / cell;
        vec2 nearest = floor(position - 0.5);
        // How far, in cells, a star's image can reach.
        float reach = (0.71 * side + 1.0) / cellPixels;
        for (int j = 0; j < 4; j++) {
            vec2 index = nearest + vec2(float(j & 1), float(j >> 1));
            vec3 seed = vec3(mod(index.x, around), index.y, float(k) * 17.3);
            vec3 h = hash33(seed) * 0.5 + 0.5;
            if (h.x >= OCCUPANCY) {
                continue;
            }
            vec3 place = hash33(seed + vec3(91.7, 37.1, 5.3)) * 0.5 + 0.5;
            vec2 starCell = index + place.xy;
            vec2 apart = abs(starCell - position);
            if (max(apart.x, apart.y) > reach) {
                continue;
            }
            float z = clamp(starCell.y * cell, -1.0, 1.0);
            float ring = sqrt(1.0 - z * z);
            vec3 star = vec3(ring * cos(starCell.x * cell), ring * sin(starCell.x * cell), z);
            // Box-Muller turns two uniform hashes into a normal deviate for the log-normal brightness (mean 1).
            float normal = sqrt(-2.0 * log(max(h.y, 1.0e-4))) * cos(2.0 * PI * h.z);
            float brightness = exp(SPREAD * normal - 0.5 * SPREAD * SPREAD);
            // Equal-area cells: each covers cell^2 steradians.
            float flux = share * cell * cell / OCCUPANCY * brightness;
            vec2 pixels = pixel_offset(star - g, perPixelX, perPixelY);
            float covered = flux * turned_square_coverage(pixels, side, 1.5707963 * place.z) * gathered;
            vec3 tint = mix(vec3(1.0, 0.86, 0.72), vec3(0.82, 0.89, 1.0), fract(place.z * 7.13));
            stars += covered * mix(vec3(1.0), tint, 0.5);
        }
        around *= 2.0;
    }
    return vec4(taken, stars);
}

// --- Meteors ---

// Meteors, scheduled from the clock so they need no CPU work: time is cut into slots, and hashes of the slot
// and the night decide whether a meteor falls in it, where, and how. Most nights bring an occasional sporadic
// meteor; about one night in fourteen has a shower, with meteors streaming away from one radiant among the
// stars. Each meteor brightens and fades smoothly over half a second to a second.
const float METEOR_SLOT_SECONDS = 3.0;
const float SPORADIC_CHANCE = 0.04;
const float SHOWER_CHANCE = 0.45;
const float SHOWER_NIGHT_CHANCE = 0.07;

vec3 unit_direction(float u, float v) {
    float y = 2.0 * u - 1.0;
    float a = 2.0 * PI * v;
    float r = sqrt(max(1.0 - y * y, 0.0));
    return vec3(r * cos(a), y, r * sin(a));
}

vec3 meteor_light(vec3 dir, float pixelAngle) {
    float night = SkyState.w;
    bool shower = hash13(vec3(night, 3.7, 1.1)) < SHOWER_NIGHT_CHANCE;
    float chance = shower ? SHOWER_CHANCE : SPORADIC_CHANCE;
    // The radiant is fixed among the stars at a point 35 to 80 degrees high at midnight, where the celestial
    // frame is turned so that world (x, y, z) is celestial (z, -y, x); showers are best seen late in the night.
    float radiantAltitude = radians(mix(35.0, 80.0, hash13(vec3(night, 8.1, 2.9))));
    float radiantAzimuth = 2.0 * PI * hash13(vec3(night, 4.4, 7.3));
    vec3 midnightRadiant = vec3(cos(radiantAltitude) * cos(radiantAzimuth), sin(radiantAltitude), cos(radiantAltitude) * sin(radiantAzimuth));
    vec3 radiant = mat3(CelestialToWorld) * vec3(midnightRadiant.z, -midnightRadiant.y, midnightRadiant.x);
    float currentSlot = floor(SkyState.x / METEOR_SLOT_SECONDS);
    vec3 light = vec3(0.0);
    // A meteor lasts less than a slot, so only the current and previous slots can show one.
    for (int k = 0; k < 2; k++) {
        float slot = currentSlot - float(k);
        vec3 seed = vec3(slot, night, 0.5);
        if (hash13(seed + vec3(0.0, 0.0, 1.3)) >= chance) {
            continue;
        }
        float duration = 0.5 + 0.5 * hash13(seed + vec3(2.1));
        float age = SkyState.x - (slot + hash13(seed + vec3(3.7))) * METEOR_SLOT_SECONDS;
        if (age < 0.0 || age > duration) {
            continue;
        }
        vec3 origin;
        vec3 travel;
        if (shower) {
            // Start 15 to 60 degrees from the radiant and travel directly away from it.
            vec3 side = normalize(cross(radiant, unit_direction(hash13(seed + vec3(4.9)), hash13(seed + vec3(5.3)))));
            float offset = radians(mix(15.0, 60.0, hash13(seed + vec3(6.1))));
            origin = cos(offset) * radiant + sin(offset) * side;
            travel = normalize(origin - radiant * dot(origin, radiant));
        } else {
            origin = unit_direction(mix(0.71, 1.0, hash13(seed + vec3(4.9))), hash13(seed + vec3(5.3)));
            travel = normalize(cross(origin, unit_direction(hash13(seed + vec3(6.1)), hash13(seed + vec3(6.7)))));
        }
        if (origin.y < 0.25) {
            continue;
        }
        float path = mix(0.12, 0.35, hash13(seed + vec3(7.3)));
        float progress = age / duration;
        float head = path * progress;
        float tail = max(head - mix(0.06, 0.16, hash13(seed + vec3(8.9))), 0.0);
        vec3 normal = cross(origin, travel);
        float across = dot(dir, normal);
        float along = atan(dot(dir, travel), dot(dir, origin));
        float trail = smoothstep(tail, head + 1.0e-4, along) * (1.0 - smoothstep(head, head + 2.0 * pixelAngle, along));
        float core = exp(-0.5 * pow(across / (0.9 * pixelAngle), 2.0));
        float strength = mix(0.35, 0.9, hash13(seed + vec3(9.7))) * sin(PI * progress);
        vec3 tint = mix(vec3(1.0, 0.95, 0.85), vec3(0.80, 1.0, 0.88), hash13(seed + vec3(10.3)));
        light += tint * strength * trail * core;
    }
    return light;
}

void main() {
    vec3 dir = normalize(worldDirection);
    float clearSky = SkyState.y;
    vec3 color = vec3(0.0);
    float background = exp(LN10 * logBackground);
    float natural = natural_sky(dir);
    float limit = limiting_magnitude_for(background);
    // Angular size of a pixel, taken in uniform control flow for the meteor lines.
    float pixelAngle = max(length(fwidth(dir)), 1.0e-5);
    float transmission = exp(-0.4 * LN10 * extinction_magnitudes(dir)) * sky_fog_visibility(dir) * clearSky * clearSky;

    vec3 galactic = mat3(CelestialToGalactic) * (transpose(mat3(CelestialToWorld)) * dir);
    // Screen derivatives, taken in uniform control flow, for star images drawn here.
    vec3 perPixelX = dFdx(galactic);
    vec3 perPixelY = dFdy(galactic);

    // Below about SQM 17.5 even the brightest star clouds are far under the threshold of seeing.
    if (dir.y > -0.02 && background < 60.0 * sqm_to_luminance(NATURAL_ZENITH_SQM)) {
        // The mip level follows the pixel's angular size against a texel's height here (texels are never wider than
        // tall), computed directly rather than from screen derivatives, which jump where longitude wraps.
        float latitude = asin(clamp(galactic.z, -1.0, 1.0));
        float texelAngle = radians(180.0 * GALAXY_LATITUDE_K / sinh(GALAXY_LATITUDE_K)) / float(textureSize(GalaxySampler, 0).y)
                * galaxy_texel_scale(latitude);
        vec2 uv = galaxy_uv(galactic);
        // The mip level whose texels are the size of a pixel; below 0 the texture is magnified.
        float pixelLevel = log2(pixelAngle / texelAngle);
        vec4 baked = galaxy_sample(uv, max(pixelLevel, 0.0));
        // The Milky Way's light, as far as the view resolves it, is drawn as stars. The Magellanic Clouds are near
        // enough that half their light, in supergiants and clusters, turns grainy too.
        // Only the Milky Way's light above the high-latitude starlight counts, as that is part of the natural sky
        // already; the floor is never taken from the light of anything beyond.
        vec3 milkyWay = baked.rgb * transmission;
        float milkyWayLuminance = dot(milkyWay, LUMA);
        milkyWay *= max(milkyWayLuminance - STARLIGHT_FLOOR * transmission, 0.0) / max(milkyWayLuminance, 1.0e-6);
        vec3 magellanic = magellanic_clouds(galactic, 4.0 * pixelAngle) * transmission;
        vec3 galaxy = milkyWay + 0.5 * magellanic;
        float excess = dot(galaxy, LUMA);
        vec3 chroma = galaxy / max(excess, 1.0e-6);
        vec4 stars = excess > 0.0 ? galaxy_stars(galactic, perPixelX, perPixelY) : vec4(0.0);
        // The nearby dark clouds stand in front of nearly all of it. The remaining glow lies behind
        // them; of the stars, a share stands in front, as foreground stars do over the real Pipe Nebula and Coalsack.
        // The baked clouds hold all the detail a pixel shows while their texels are no larger than a pixel; zoomed in
        // further, the clouds are worked out per pixel, taking over within one mip level.
        vec4 nebulae = textureLod(DarkNebulaSampler, uv, max(pixelLevel, 0.0));
        float perPixel = clamp(-pixelLevel, 0.0, 1.0);
        if (perPixel > 0.0) {
            nebulae = mix(nebulae, dark_nebulae(galactic, 4.0 * pixelAngle), perPixel);
        }
        galaxy = galaxy * (1.0 - stars.x) * nebulae.rgb
                + excess * chroma * stars.yzw * mix(nebulae.rgb, vec3(1.0), FOREGROUND_STARS);
        // Farther galaxies are too far for their stars to resolve; they stay glows, sharp to the pixel.
        vec3 light = galaxy + 0.5 * magellanic + (andromeda(galactic, pixelAngle) + triangulum(galactic, pixelAngle)
                + bright_nebulae(galactic, 4.0 * pixelAngle)) * transmission;
        // Each part of the sky's glow is seen by its own contrast against the sky, so it fades into a brightening
        // sky, the bright core outlasts the faint arms, and the core does not saturate.
        color += glow_display(light, background);

        // Airglow: a faint green band 10 to 20 degrees above the horizon, seen only on the darkest nights.
        float airglow = exp(-pow((altitude_degrees(dir) - 12.0) / 9.0, 2.0));
        color += AIRGLOW_COLOR * 0.006 * airglow * perceived_fraction(0.18 * airglow, background, natural) * clearSky;
    }

    // Meteors are bright, so they show until the sky hides all but the brightest stars.
    if (dir.y > 0.0) {
        color += meteor_light(dir, pixelAngle) * smoothstep(0.5, 3.0, limit) * transmission;
    }

    // The sky brightened by moonlight and skyglow, so features sink into a brighter sky rather than just dimming.
    color += skyBrightening;

    // Static dither of half a display step where anything is added, against banding in these faint gradients.
    if (max(color.r, max(color.g, color.b)) > 0.0) {
        color += (hash13(vec3(gl_FragCoord.xy, 7.0)) - 0.5) / 255.0;
    }
    fragColor = vec4(color, 1.0);
}
