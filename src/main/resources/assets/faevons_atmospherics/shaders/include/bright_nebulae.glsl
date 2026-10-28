#ifndef FAEVONS_ATMOSPHERICS_BRIGHT_NEBULAE_GLSL
#define FAEVONS_ATMOSPHERICS_BRIGHT_NEBULAE_GLSL

#include <faevons_atmospherics:noise.glsl>
#include <faevons_atmospherics:galaxy_map.glsl>

// The large emission nebulae, drawn per pixel so they stay sharp at any zoom: their outlines are ragged, their gas
// gathers in soft clouds and knots streaked faintly by the stars that light them, patches of dust lie in them, and
// structure keeps coming down to a few pixels as the view zooms in. The Orion Nebula, the brightest and most familiar,
// is drawn from its photographed shape instead (orion_nebula). Positions and sizes are catalogued: (l, b) in degrees,
// radius in degrees, and observed peak visual surface brightness in units of the natural sky (most of their light is
// hydrogen-alpha red, which the dark-adapted eye barely sees, so these are far fainter than photographs suggest); axis
// ratio, tilt of the long axis (degrees, from increasing longitude toward north), and shape (0 for a filled cloud, or
// the inner radius of a shell as a fraction of the outer one), and the visual extinction in front (magnitudes).
const int BRIGHT_NEBULA_COUNT = 19;
const vec4 BRIGHT_NEBULA_PLACE[BRIGHT_NEBULA_COUNT] = vec4[](
    vec4(287.6, -0.8, 1.0, 4.0),      // Carina Nebula (NGC 3372)
    vec4(85.3, -0.6, 1.3, 0.5),       // North America and Pelican (NGC 7000, IC 5070)
    vec4(206.30, -2.07, 0.65, 0.6),   // Rosette Nebula (C49) around the cluster C50
    vec4(6.0, -1.2, 0.4, 3.0),        // Lagoon Nebula (M8)
    vec4(7.0, -0.25, 0.15, 1.2),      // Trifid Nebula (M20)
    vec4(16.95, 0.8, 0.25, 0.5),      // Eagle Nebula (M16)
    vec4(15.05, -0.67, 0.15, 2.5),    // Omega Nebula (M17)
    vec4(134.8, 0.94, 0.6, 0.12),     // Heart Nebula (IC 1805)
    vec4(137.2, 0.96, 0.6, 0.1),      // Soul Nebula (IC 1848)
    vec4(160.6, -12.05, 1.25, 0.1),   // California Nebula (NGC 1499)
    vec4(99.3, 3.7, 1.5, 0.12),       // IC 1396
    vec4(74.0, -8.6, 1.5, 0.15),      // Veil Nebula, a supernova remnant's shell
    vec4(195.1, -12.0, 4.0, 0.05),    // Lambda Orionis ring (Sh2-264)
    vec4(206.4, -16.8, 7.0, 0.06),    // Barnard's Loop
    vec4(294.85, -1.65, 0.5, 0.25),   // Running Chicken Nebula (IC 2944)
    vec4(353.2, 0.9, 0.4, 0.3),       // NGC 6357
    vec4(351.1, 0.5, 0.3, 0.3),       // Cat's Paw Nebula (NGC 6334)
    vec4(6.3, 23.6, 5.0, 0.03),       // Sh2-27 around Zeta Ophiuchi
    vec4(258.0, -2.0, 18.0, 0.02)     // Gum Nebula
);
const vec4 BRIGHT_NEBULA_SHAPE[BRIGHT_NEBULA_COUNT] = vec4[](
    vec4(0.85, 30.0, 0.0, 1.5),
    vec4(0.8, 10.0, 0.0, 1.5),
    vec4(0.9, 0.0, 0.35, 1.5),
    vec4(0.5, 5.0, 0.0, 1.0),
    vec4(0.9, 0.0, 0.0, 1.2),
    vec4(0.8, 30.0, 0.0, 2.5),
    vec4(0.6, -20.0, 0.0, 2.5),
    vec4(0.85, 0.0, 0.5, 2.5),
    vec4(0.8, 0.0, 0.4, 2.5),
    vec4(0.3, -40.0, 0.0, 1.5),
    vec4(0.9, 0.0, 0.6, 1.5),
    vec4(0.9, 0.0, 0.85, 0.3),
    vec4(0.95, 0.0, 0.6, 0.5),
    vec4(0.8, 90.0, 0.8, 0.5),
    vec4(0.8, 0.0, 0.0, 1.5),
    vec4(0.8, 0.0, 0.0, 2.5),
    vec4(0.8, 0.0, 0.0, 2.5),
    vec4(0.9, 0.0, 0.0, 1.0),
    vec4(0.8, 0.0, 0.6, 0.5)
);
// Oxygen share of the bright core, and strength of the dust lanes inside.
const vec2 BRIGHT_NEBULA_LOOK[BRIGHT_NEBULA_COUNT] = vec2[](
    vec2(0.3, 1.0), vec2(0.1, 0.6), vec2(0.1, 0.8), vec2(0.3, 0.8), vec2(0.2, 0.5), vec2(0.2, 0.8), vec2(0.3, 0.6),
    vec2(0.1, 0.6), vec2(0.1, 0.6), vec2(0.05, 0.4), vec2(0.1, 0.8), vec2(0.6, 0.0), vec2(0.05, 0.3), vec2(0.05, 0.2),
    vec2(0.1, 0.6), vec2(0.1, 0.6), vec2(0.1, 0.6), vec2(0.05, 0.3), vec2(0.1, 0.2)
);

const int CARINA = 0;
const int LAGOON = 3;
const int TRIFID = 4;
const int VEIL = 11;

const vec3 HYDROGEN_COLOR = vec3(1.0, 0.36, 0.46);
const vec3 OXYGEN_COLOR = vec3(0.62, 1.0, 0.92);

// Gaussian in degrees around a galactic position.
float spot(vec3 g, float l, float b, float sigma) {
    float d = degrees(length(g - galactic_direction(l, b))) / sigma;
    return exp(-0.5 * d * d);
}

// A straight dark lane through `from` toward `angle` (degrees, from increasing longitude toward north), in the
// nebula's offsets s (degrees); returns its optical depth.
float lane(vec2 s, vec2 from, float angle, float width, float reach, float depth) {
    vec2 axis = vec2(cos(radians(angle)), sin(radians(angle)));
    vec2 d = s - from;
    float along = dot(d, axis);
    float across = dot(d, vec2(-axis.y, axis.x));
    return depth * exp(-0.5 * across * across / (width * width))
            * smoothstep(-0.2 * reach, 0.0, along) * smoothstep(reach, 0.6 * reach, along);
}

// The Orion Nebula (M42) and De Mairan's Nebula (M43), from their photographed shape, laid out in arcminutes east and
// north of the Trapezium: the small, brilliant Huygens region around it, greenish with oxygen light, bounded to the
// south-east by the sharp Orion Bar, and a bright inner body reaching south from it; a loop of bright rims around a
// dimmer cavity to the south, about 27 arcminutes across, with the Huygens region at its northern end and the rims
// fading where the loop opens to the south; the dark bay (the Fish's Mouth) cutting in from the east between the
// Huygens region and M43, the comma around Nu Orionis to the north. All of it lies in soft clouds with faint streaks
// radiating from the Trapezium. Surface brightness peaks near 16.5 mag/arcsec^2 in the Huygens region and falls to
// about 21 on the outer rims.
vec3 orion_nebula(vec3 g, float smallest) {
    vec3 trapezium = galactic_direction(209.0107, -19.3841);
    if (dot(g, trapezium) < cos(radians(0.7))) {
        return vec3(0.0);
    }
    // East is 63.1 degrees from increasing longitude toward north here.
    vec2 p = sky_offset(g, trapezium, 63.1) * 60.0;
    float sf = degrees(smallest) * 60.0;
    float r = length(p);
    vec3 q = vec3(p / 9.0, 4.2);
    float edge = turbulence(q * 1.3 + vec3(2.1, 7.7, 0.0), 1.0, sf / 9.0, 6).x;

    // The loop: brightest along its northern half next to the Huygens region and on its eastern side, fading toward
    // the open south, with the cavity inside dimmer and faint wisps outside.
    vec2 c = (p - vec2(-7.0, -10.0)) / vec2(14.0, 12.5);
    float loop = length(c) * exp(0.1 * edge);
    float rims = exp(-0.5 * pow((loop - 1.0) / 0.12, 2.0)) * mix(0.55, 1.1, smoothstep(-0.4, 0.8, c.x))
            * smoothstep(-0.85, -0.05, c.y);
    // Wispy filaments running along the rims: noise that changes quickly across the loop and slowly around it.
    vec3 alongRims = vec3(normalize(c + vec2(1.0e-4)) * 1.6, loop * 16.0);
    float filaments = lognormal(turbulence(alongRims, 1.0, sf / 13.0 * 16.0, 6), 0.5);
    rims *= filaments;
    float cavity = smoothstep(1.0, 0.8, loop);
    float wisps = exp(-max(loop - 1.0, 0.0) / 0.2) * (1.0 - cavity);
    float glow = 0.16 * cavity + 0.06 * wisps;

    // The Huygens region and the bright inner body reaching south from it.
    vec2 h = (p - vec2(-0.5, -0.8)) / vec2(1.8, 2.3);
    float huygens = exp(-0.5 * dot(h, h));
    vec2 inner = (p - vec2(-2.0, -6.0)) / vec2(5.0, 7.0);
    float innerBody = exp(-0.5 * dot(inner, inner));
    // The Orion Bar, a thin bright ridge 2 arcminutes south-east of the Trapezium running north-east to south-west,
    // with the nebula dimmer past it.
    vec2 barAxis = vec2(0.7071, 0.7071);
    vec2 fromBar = p - vec2(1.5, -1.5);
    float along = dot(fromBar, barAxis);
    float across = dot(fromBar, vec2(barAxis.y, -barAxis.x));
    float bar = exp(-0.5 * pow(across / max(0.25, sf), 2.0)) * exp(-0.5 * pow(along / 1.8, 2.0));
    float beyondBar = mix(1.0, 0.55, smoothstep(-0.2, 0.6, across) * exp(-0.5 * pow(along / 3.0, 2.0)));
    // M43: a comma around Nu Orionis, its southern and eastern sides bitten off by the dark bay.
    vec2 m = (p - vec2(3.4, 7.2)) / vec2(1.4, 1.7);
    float m43 = exp(-0.5 * dot(m, m));

    // Soft clouds and knots down to the pixel, and faint streaks radiating from the Trapezium (noise on the circle of
    // directions, stretched along the radius).
    float clouds = lognormal(turbulence_with_gain(q, 1.0, sf / 9.0, 9, 0.55), 0.4);
    vec3 radial = vec3(p / max(r, 0.3) * 4.0, log(max(r, 0.3)) * 0.7);
    float streaks = lognormal(turbulence(radial, 1.0, sf / max(r, 0.3) * 4.0, 6), 0.08);
    float hydrogen = 5.0 * glow * clouds * streaks + 6.0 * m43 * clouds;
    float rimLight = (5.0 * rims + 8.0 * innerBody * streaks) * beyondBar * clouds;
    float oxygen = (25.0 * huygens + 12.0 * bar) * mix(1.0, clouds, 0.6);
    // The rims, inner body and core glow in oxygen as well as hydrogen, so they look paler than the deep red cavity.
    vec3 light = HYDROGEN_COLOR * hydrogen + mix(HYDROGEN_COLOR, OXYGEN_COLOR, 0.35) * rimLight
            + mix(HYDROGEN_COLOR, OXYGEN_COLOR, 0.65) * oxygen;

    // The dark bay from 2 arcminutes north-east of the Trapezium out east, widening; dust around M43's southern and
    // eastern sides; and dark patches over the body.
    float bay = lane(p, vec2(1.6, 1.8), 12.0, 1.1, 13.0, 3.0) * smoothstep(-1.0, 6.0, p.x + 2.0)
            + lane(p, vec2(1.6, 1.8), 12.0, 2.6, 13.0, 1.2);
    float m43Dust = 1.8 * exp(-0.5 * dot((p - vec2(5.2, 5.6)) / vec2(1.2, 1.0), (p - vec2(5.2, 5.6)) / vec2(1.2, 1.0)));
    float patches = 0.5 * smoothstep(0.7, 1.8, turbulence(q * 0.8 + vec3(6.3, 1.1, 2.2), 1.0, sf / 9.0 * 0.8, 7).x);
    // About a magnitude of reddening dust lies in front of the whole nebula.
    return light * exp(-(bay + m43Dust + patches) * REDDENING - (REDDENING - 1.0) / 1.086) * smoothstep(40.0, 32.0, r);
}

// Light of the bright nebulae toward g in units of the natural sky, reddened by the dust in front of each. Structure
// finer than smallestAngle (radians), a few pixels, is left out so it never shows as grain.
vec3 bright_nebulae(vec3 g, float smallestAngle) {
    vec3 light = vec3(0.0);
    float smallest = degrees(smallestAngle);
    float longitude = degrees(atan(g.y, g.x));
    float latitude = degrees(asin(clamp(g.z, -1.0, 1.0)));
    float squeeze = cos(radians(latitude));
    for (int i = 0; i < BRIGHT_NEBULA_COUNT; i++) {
        vec4 place = BRIGHT_NEBULA_PLACE[i];
        vec4 shape = BRIGHT_NEBULA_SHAPE[i];
        float radius = place.z;
        float dl = longitude - place.x;
        dl = (dl - 360.0 * floor((dl + 180.0) / 360.0)) * squeeze;
        float db = latitude - place.y;
        if (dl * dl + db * db > 2.6 * radius * radius) {
            continue;
        }
        vec3 centre = galactic_direction(place.x, place.y);
        vec2 s = sky_offset(g, centre, shape.y);
        float seed = float(i) * 5.17;
        float sf = smallest / radius;
        // Offsets in units of the nebula's radius, and a ragged outline. The gas's structure is laid on the unwarped
        // offsets: warping it too would smear it into swirls.
        vec2 u = vec2(s.x, s.y / shape.x) / radius;
        vec3 w = vec3(u * 1.2, seed);
        float r = length(u + 0.18 * vec2(turbulence(w, 1.0, sf, 3).x, turbulence(w + vec3(4.4, 1.9, 0.0), 1.0, sf, 3).x));
        if (r > 1.6) {
            continue;
        }
        float profile;
        if (shape.z > 0.0) {
            // A shell is brightest where the line of sight grazes it, just inside its outer edge.
            float inner = shape.z;
            profile = exp(-0.5 * pow((r - 0.5 * (1.0 + inner)) / (0.22 * (1.0 - inner) + 0.02), 2.0));
        } else {
            profile = exp(-2.5 * r * r) + 0.6 * exp(-25.0 * r * r);
        }
        // Gas in soft clouds and knots, streaked faintly outward from the stars that light it, down to the pixel, with
        // patches of dust within.
        vec3 q = vec3(u * 3.0, seed);
        float qf = sf * 3.0;
        float clouds = lognormal(turbulence_with_gain(q + vec3(5.3, 2.9, 7.1), 1.0, qf, 9, 0.55), 0.6);
        vec3 radial = vec3(atan(u.y, u.x) * 2.5, log(max(length(u), 0.02)) * 1.5, seed + 3.0);
        float streaks = lognormal(turbulence(radial * vec3(2.0, 6.0, 1.0), 1.0, qf * 4.0, 6), 0.25);
        float dust = BRIGHT_NEBULA_LOOK[i].y
                * smoothstep(0.6, 1.8, turbulence_with_gain(q * 0.6 + vec3(9.1, 0.7, 3.3), 1.0, qf * 0.6, 7, 0.62).x);
        float brightness = place.w * profile * clouds * streaks;
        vec3 color = mix(HYDROGEN_COLOR, OXYGEN_COLOR, BRIGHT_NEBULA_LOOK[i].x * exp(-4.0 * r * r));
        vec3 nebula = color * brightness;

        // Signature features of the famous ones.
        if (i == LAGOON) {
            // The lane that names it, and the bright Hourglass near its western end.
            dust += lane(s, vec2(0.05, -0.08), 20.0, 0.03, 0.5, 1.5) + lane(s, vec2(0.05, -0.08), 200.0, 0.03, 0.4, 1.5);
            nebula += OXYGEN_COLOR * 12.0 * spot(g, 5.97, -1.173, 0.012);
        } else if (i == TRIFID) {
            // Three dark lanes meeting near the centre.
            for (int k = 0; k < 3; k++) {
                dust += lane(s, vec2(0.0), 25.0 + 120.0 * float(k), 0.008, 0.16, 2.0);
            }
        } else if (i == CARINA) {
            // The Keyhole by Eta Carinae, and the dark V of dust across the middle.
            dust += 2.0 * spot(g, 287.61, -0.854, 0.05);
            dust += lane(s, vec2(0.0, -0.05), 60.0, 0.08, 0.9, 1.2) + lane(s, vec2(0.0, -0.05), 120.0, 0.08, 0.9, 1.2);
        } else if (i == VEIL) {
            // Thin, braided filaments along the shell.
            float filaments = ridges(turbulence(q + vec3(1.7, 4.2, 6.6), 1.0, qf, 9), 0.3);
            nebula *= 0.3 + 2.0 * pow(filaments / 2.5, 2.0);
        }
        // Brightness is as observed, already through the dust in front; that dust only reddens it.
        float aV = shape.w / 1.086;
        light += nebula * exp(-aV * (REDDENING - 1.0) - dust * REDDENING) * smoothstep(1.6, 1.2, r);
    }
    return light + orion_nebula(g, smallestAngle);
}

#endif
