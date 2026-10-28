#ifndef FAEVONS_ATMOSPHERICS_DARK_NEBULAE_GLSL
#define FAEVONS_ATMOSPHERICS_DARK_NEBULAE_GLSL

#include <faevons_atmospherics:noise.glsl>
#include <faevons_atmospherics:galaxy_map.glsl>

// The named dark clouds within a few hundred parsecs: the Pipe Nebula, the Ophiuchus clouds and streamers, the Dark
// Horse, Lupus, Corona Australis, the Coalsack, the Musca filament, Chamaeleon, the Aquila and Cygnus rifts and the Great
// Rift's southern end north of the core, Taurus, Perseus, Orion and the Cepheus Flare. They stand in front of nearly all of the Milky Way's light, so they are drawn
// over the baked galaxy per pixel, absorbing the light behind them, and stay sharp at any zoom.
//
// Each cloud lies along a gently curved spine: centre (l, b), length and width in degrees; tilt of the spine (degrees,
// from increasing longitude toward north), its bend (sagitta, degrees), the visual extinction through its densest part
// (magnitudes), and the share of the Milky Way's light that lies in front of it (non-zero for the more distant clouds).
// Outlines follow their catalogued extent; the ragged edges, clumps and strands inside are turbulence.
const int DARK_NEBULA_COUNT = 23;
const vec4 DARK_NEBULA_PLACE[DARK_NEBULA_COUNT] = vec4[](
    vec4(359.2, 5.6, 5.0, 0.45),     // Pipe Nebula, stem
    vec4(1.3, 4.1, 2.4, 1.4),        // Pipe Nebula, bowl (B78)
    vec4(357.1, 7.1, 0.9, 0.6),      // Pipe Nebula, mouthpiece (B59)
    vec4(353.2, 16.6, 1.6, 0.9),     // Rho Ophiuchi cloud (L1688)
    vec4(355.3, 15.2, 5.0, 0.35),    // Ophiuchus streamer (L1709)
    vec4(356.0, 17.6, 6.0, 0.4),     // Ophiuchus streamer (L1755)
    vec4(3.0, 7.0, 4.5, 1.6),        // the Dark Horse's body and the Snake (B63 to B72)
    vec4(339.3, 13.0, 8.0, 0.9),     // Lupus clouds
    vec4(359.6, -17.9, 2.6, 0.5),    // Corona Australis
    vec4(303.2, -0.4, 6.0, 4.5),     // Coalsack
    vec4(301.0, -8.6, 3.0, 0.12),    // Musca filament
    vec4(297.1, -15.6, 2.2, 0.9),    // Chamaeleon I
    vec4(302.3, -15.6, 3.5, 1.4),    // Chamaeleon II and III
    vec4(28.0, 4.0, 20.0, 6.0),      // Aquila Rift
    vec4(31.5, 9.5, 10.0, 4.0),      // Serpens
    vec4(78.0, 1.5, 16.0, 4.0),      // Cygnus Rift
    vec4(48.4, -5.7, 1.0, 0.4),      // Barnard's E (B142, B143)
    vec4(171.0, -15.0, 14.0, 5.0),   // Taurus clouds
    vec4(159.0, -20.0, 7.0, 2.5),    // Perseus clouds
    vec4(211.5, -19.3, 7.0, 1.6),    // Orion A
    vec4(206.5, -15.5, 4.0, 2.0),    // Orion B
    vec4(110.0, 14.0, 10.0, 5.0),    // Cepheus Flare
    vec4(0.5, 2.6, 12.0, 2.6)        // the Great Rift's southern end, the dark lanes along the core's north side
);
const vec4 DARK_NEBULA_SHAPE[DARK_NEBULA_COUNT] = vec4[](
    vec4(-35.0, 0.3, 4.0, 0.02),
    vec4(-20.0, 0.0, 5.0, 0.02),
    vec4(30.0, 0.0, 6.0, 0.02),
    vec4(-30.0, 0.0, 3.5, 0.02),
    vec4(-38.0, 0.4, 1.5, 0.02),
    vec4(-30.0, -0.4, 1.2, 0.02),
    vec4(60.0, 0.5, 3.0, 0.02),
    vec4(95.0, 0.8, 1.2, 0.02),
    vec4(140.0, 0.1, 2.0, 0.02),
    vec4(10.0, 0.0, 1.6, 0.05),
    vec4(105.0, 0.05, 1.5, 0.02),
    vec4(20.0, 0.0, 1.5, 0.02),
    vec4(-30.0, 0.3, 1.0, 0.02),
    vec4(10.0, 1.5, 2.0, 0.05),
    vec4(-20.0, 0.5, 0.8, 0.05),
    vec4(5.0, 0.5, 2.5, 0.3),
    vec4(0.0, 0.0, 3.0, 0.2),
    vec4(25.0, 1.0, 1.0, 0.0),
    vec4(30.0, 0.3, 1.2, 0.05),
    vec4(10.0, 0.3, 1.5, 0.1),
    vec4(60.0, 0.0, 1.2, 0.1),
    vec4(40.0, 1.0, 0.8, 0.05),
    vec4(5.0, 0.4, 3.0, 0.1)
);

// The catalogued extinctions are through each cloud's densest core; most of a cloud is thinner than that.
const float DARK_NEBULA_OPACITY = 0.7;

// Transmission of the light behind the named dark clouds toward g (rgb, reddened as dust reddens it), and the visual
// optical depth they put in front of stars (a). Structure finer than smallestAngle (radians), about three pixels, is
// left out so it never shows as pixel grain.
vec4 dark_nebulae(vec3 g, float smallestAngle) {
    vec3 transmission = vec3(1.0);
    float depth = 0.0;
    float smallest = degrees(smallestAngle);
    // Clouds out of reach are skipped on longitude and latitude alone, before any vector work.
    float longitude = degrees(atan(g.y, g.x));
    float latitude = degrees(asin(clamp(g.z, -1.0, 1.0)));
    float squeeze = cos(radians(latitude));
    for (int i = 0; i < DARK_NEBULA_COUNT; i++) {
        vec4 place = DARK_NEBULA_PLACE[i];
        vec4 shape = DARK_NEBULA_SHAPE[i];
        float cloudLength = place.z;
        float cloudWidth = place.w;
        float reach = 0.6 * cloudLength + cloudWidth;
        float dl = longitude - place.x;
        dl = (dl - 360.0 * floor((dl + 180.0) / 360.0)) * squeeze;
        float db = latitude - place.y;
        if (dl * dl + db * db > reach * reach) {
            continue;
        }
        vec3 centre = galactic_direction(place.x, place.y);
        float seed = float(i) * 7.31;
        vec2 s = sky_offset(g, centre, shape.x);
        float sf = smallest / cloudWidth;
        // Ragged outline: the cloud's own coordinates are warped gently on the scale of its width.
        vec3 w = vec3(s / cloudWidth * 0.6, seed);
        s += cloudWidth * 0.25 * vec2(turbulence(w, 1.0, sf, 2).x, turbulence(w + vec3(5.2, 1.3, 0.0), 1.0, sf, 2).x);
        float t = 2.0 * s.x / cloudLength;
        float across = (s.y - shape.y * (1.0 - t * t)) / (0.5 * cloudWidth);
        // The width swells and narrows along the spine, and the ends taper off.
        float thickness = exp(0.3 * turbulence(vec3(0.5 * s.x / cloudWidth, seed, 2.0), 1.0, sf * 0.5, 3).x);
        float envelope = exp(-0.5 * across * across / (thickness * thickness)) * exp(-2.5 * pow(abs(t), 4.0));
        if (envelope < 1.0e-3) {
            continue;
        }
        // Clumps and faint strands inside, somewhat drawn out along the spine as real filaments are.
        vec3 q = vec3(0.7 * s.x / cloudWidth, s.y / cloudWidth, seed + 9.0);
        float density = lognormal(turbulence(q, 1.5, sf, 9), 0.5);
        float strands = ridges(turbulence(q + vec3(3.1, 7.7, 0.0), 2.0, sf, 8), 0.5);
        float tau = DARK_NEBULA_OPACITY * shape.z / 1.086 * envelope * density * (0.75 + 0.25 * strands);
        float behind = 1.0 - shape.w;
        transmission *= shape.w + behind * exp(-tau * REDDENING);
        depth += behind * tau;
    }
    return vec4(transmission, depth);
}

#endif
