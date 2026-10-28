#ifndef FAEVONS_ATMOSPHERICS_MAGELLANIC_CLOUDS_GLSL
#define FAEVONS_ATMOSPHERICS_MAGELLANIC_CLOUDS_GLSL

#include <faevons_atmospherics:noise.glsl>
#include <faevons_atmospherics:galaxy_map.glsl>

// Light of the Large and Small Magellanic Clouds toward g, in units of the natural sky, drawn per pixel so their star
// clouds and nebulae stay sharp when zoomed. The Large Cloud (V 0.9) is a nearly face-on disc with a bright, smooth,
// off-centre bar and the brilliant Tarantula Nebula at the bar's north-east end; the Small Cloud (V 2.7) is elongated,
// with NGC 346 at its north-eastern end. Both are broad star clouds made granular by smaller ones, down to structure a
// few pixels across (smallestAngle, radians), strewn with pink star-forming knots and larger complexes. Their light is
// seen through the Milky Way's thin dust at these latitudes (about 0.2 magnitudes).
vec3 magellanic_clouds(vec3 g, float smallestAngle) {
    vec3 light = vec3(0.0);
    // One unit of these noise coordinates is about a degree.
    vec3 q = g * 57.3;
    float sf = degrees(smallestAngle);
    vec3 large = galactic_direction(280.47, -32.89);
    if (dot(g, large) > cos(radians(9.0))) {
        // Disc major axis at position angle 170 degrees and the bar at 115, turned into the galactic frame.
        vec2 s = sky_offset(g, large, 0.0);
        vec2 discAxis = vec2(cos(radians(21.0)), sin(radians(21.0)));
        vec2 barAxis = vec2(cos(radians(76.0)), sin(radians(76.0)));
        float disc = exp(-length(vec2(dot(s, discAxis), dot(s, vec2(-discAxis.y, discAxis.x)) / 0.85)) / 1.5);
        vec2 fromBar = s - 0.4 * vec2(-barAxis.y, barAxis.x);
        vec2 barOffset = vec2(dot(fromBar, barAxis), dot(fromBar, vec2(-barAxis.y, barAxis.x))) / vec2(1.7, 0.45);
        float bar = exp(-0.5 * dot(barOffset, barOffset));
        float broad = lognormal(turbulence(q * 0.8, 1.0, sf * 0.8, 3), 0.4);
        float granular = lognormal(turbulence_with_gain(q * 3.0, 1.0, sf * 3.0, 8, 0.85), 0.35);
        light += vec3(0.86, 0.92, 1.0) * (1.8 * disc * broad + 3.5 * bar) * granular;
        // The Tarantula Nebula (30 Doradus), cloudy around its brilliant core, larger star-forming complexes and many
        // small knots.
        vec2 t = sky_offset(g, galactic_direction(279.46, -31.68), 0.0) / 0.12;
        float tr = length(t);
        float clouds = lognormal(turbulence_with_gain(vec3(t * 2.0, 3.3), 1.0, sf / 0.06, 8, 0.62), 0.6);
        float tarantula = exp(-0.5 * tr * tr) * clouds + 4.0 * exp(-0.5 * tr * tr / 0.04);
        float regions = smoothstep(2.0, 3.5, lognormal(turbulence(q + vec3(2.2, 7.1, 3.9), 2.0, sf, 9), 0.8));
        float knots = smoothstep(2.2, 3.8, lognormal(turbulence(q * 5.0 + vec3(6.1, 0.3, 2.7), 1.0, sf * 5.0, 6), 0.9));
        light += vec3(1.0, 0.45, 0.55) * (8.0 * tarantula + (0.8 * regions + 1.5 * knots) * disc);
    }
    vec3 small = galactic_direction(302.81, -44.33);
    if (dot(g, small) > cos(radians(5.0))) {
        // Body elongated at position angle 45 degrees.
        vec2 s = sky_offset(g, small, 44.0);
        float body = exp(-0.5 * (pow(s.x / 1.0, 2.0) + pow(s.y / 0.45, 2.0)));
        float broad = lognormal(turbulence(q * 1.2 + vec3(4.4, 1.2, 9.9), 1.0, sf * 1.2, 3), 0.35);
        float granular = lognormal(turbulence_with_gain(q * 3.0 + vec3(1.5, 8.8, 0.4), 1.0, sf * 3.0, 8, 0.85), 0.35);
        float knots = smoothstep(2.2, 3.8, lognormal(turbulence(q * 5.0 + vec3(3.9, 7.4, 1.1), 1.0, sf * 5.0, 6), 0.9));
        float ngc346 = exp(-0.5 * pow(degrees(length(g - galactic_direction(302.11, -44.94))) / max(0.04, sf), 2.0));
        light += vec3(0.88, 0.92, 1.0) * 1.6 * body * broad * granular
                + vec3(1.0, 0.45, 0.55) * (1.5 * knots * body + 3.0 * ngc346);
    }
    return light * exp(-0.2 / 1.086 * REDDENING);
}

#endif
