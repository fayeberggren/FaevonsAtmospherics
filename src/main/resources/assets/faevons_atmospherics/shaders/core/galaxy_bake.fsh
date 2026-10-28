#version 330
#extension GL_ARB_separate_shader_objects : require

#include <faevons_atmospherics:noise.glsl>
#include <faevons_atmospherics:galaxy_map.glsl>
#include <faevons_atmospherics:dark_nebulae.glsl>

// Bakes the Milky Way as seen from the Sun into a texture in galactic coordinates (see galaxy_map.glsl), once. Each
// texel's line of sight is ray-marched through a model of the Galaxy: starlight from the disc, bar and spiral arms is
// added up while dust in front absorbs it, with real colour-dependent extinction. Turbulent dust (log-normal density
// gathered into lanes and strands, as in real molecular clouds) gives the rifts and mottled star clouds through
// perspective and absorption alone. The named dark clouds within a few hundred parsecs lie in front of nearly all of this
// light, so the sky shader draws them over it at full resolution (dark_nebulae.glsl) rather than baking them.
//
// Output: rgb is the light reaching the Sun in units of the natural zenith sky's luminance; a is the V-band optical depth
// of dust in front of the generated faint stars (stars.vsh and night_sky.fsh), which lie in front of much of the dust
// that dims the Milky Way's light but behind the named dark clouds.

layout(std140) uniform GalaxyBake {
    vec4 BakeSize;   // xy: size of the texture level being baked (texels); z: angular size of a texel at b = 0 (radians)
};

layout(location = 0) out vec4 fragColor;

const float PI = 3.14159265;

// Galactocentric frame in kiloparsecs: galactic centre at the origin, x from the Sun toward the centre, y toward
// longitude 90 (the direction of rotation), z toward the north galactic pole. The Sun sits 21 pc above the plane.
const vec3 SUN = vec3(-8.2, 0.0, 0.021);

// --- Starlight ---

// Spiral arms: logarithmic spirals with a 12 degree pitch, crossing the Sun-centre line at 3.7 (Norma), 5.2
// (Scutum-Centaurus), 7.2 (Sagittarius-Carina) and 10 kpc (Perseus), plus the Local Arm through the Sun.
const float ARM_PITCH = 0.2094;
const float ARM_WIDTH = 0.28;

float spiral_arms(vec2 xy, float r) {
    float theta = atan(xy.y, xy.x);
    float winding = log(max(r, 0.6) / 7.2) / tan(ARM_PITCH);
    float arms = 0.0;
    for (int k = 0; k < 4; k++) {
        float phase = theta - (PI + winding + float(k) * 0.5 * PI);
        phase -= 2.0 * PI * floor((phase + PI) / (2.0 * PI));
        float distance = r * abs(phase) * sin(ARM_PITCH);
        // Scutum-Centaurus (k = 1) and Perseus (k = 3) are the major arms.
        float strength = (k == 1 || k == 3) ? 1.0 : 0.65;
        arms += strength * exp(-0.5 * distance * distance / (ARM_WIDTH * ARM_WIDTH));
    }
    // The Local Arm: a short spur through the Sun, from Cygnus (ahead) to Vela (behind). The angle from the Sun's side is
    // wrapped, since theta jumps from pi to -pi across the line through the Sun and the centre.
    float along = theta - PI;
    along -= 2.0 * PI * floor((along + PI) / (2.0 * PI));
    float local = exp(-0.5 * pow((r - 8.35 - 1.1 * along) / 0.2, 2.0)) * exp(-0.5 * pow(along / 0.22, 2.0));
    return arms + 0.6 * local;
}

// Starlight emitted per kiloparsec, in units of the natural zenith sky's luminance. Calibrated so that, seen from the
// Sun, the galactic pole has about 0.15 (integrated starlight is about 23.9 V mag/arcsec^2 there), the band about 1 and
// the brightest star clouds in Sagittarius 4 to 5 (20.2 mag/arcsec^2).
vec3 starlight(vec3 p, float r, float arms, float clumps, float mottle) {
    float z = abs(p.z);
    // Old thin and thick discs, swept out by the bar inside about 3 kpc; their stars are spread unevenly (mottle).
    float hole = 1.0 - 0.9 * exp(-pow(r / 3.5, 2.0));
    float thin = 0.26 * exp(-(r - 8.2) / 2.6) * exp(-z / 0.25) * hole * mottle;
    float thick = 0.03 * exp(-(r - 8.2) / 3.0) * exp(-z / 0.9) * hole;
    // The bar and bulge, its near end at positive longitudes, 27 degrees from the Sun-centre line: an ellipsoid with
    // axes of 1.7, 0.64 and 0.42 kpc, whose light seen through the dust falls about tenfold from b = -4 to -12 degrees,
    // as the bulge's measured minor-axis profile does.
    vec2 axis = vec2(-0.891, 0.454);
    float xb = dot(p.xy, axis);
    float yb = dot(p.xy, vec2(-axis.y, axis.x));
    float rs = length(vec3(xb / 1.7, yb / 0.64, p.z / 0.42));
    float bar = 24.0 * exp(-0.5 * rs * rs) * mottle;
    // Young stars crowd into the arms in clumps (OB associations, star clouds).
    float young = 0.9 * arms * exp(-(r - 8.2) / 4.0) * exp(-z / 0.1) * clumps;
    // Colours are set so that, after the typical reddening along the band, the light comes out about neutral, as the
    // dark-adapted eye (and a white-balanced photograph) sees it.
    vec3 oldColor = vec3(0.96, 0.97, 1.0);
    vec3 bulgeColor = vec3(1.0, 0.95, 0.88);
    vec3 youngColor = vec3(0.84, 0.90, 1.0);
    return oldColor * (thin + thick) + bulgeColor * bar + youngColor * young;
}

// --- Dust ---

// Optical depth per kpc (V band) of the disc dust, cleared inside the bar except for the dense central molecular zone.
// A smooth diffuse layer (120 pc thick) carries about a third of it near the Sun; the rest is in molecular clouds (85 pc
// thick, gathered in the arms) whose turbulent density is log-normal with a small filling factor, so most sightlines pass
// between clouds, and whose sheets cut each ray's slice of the sky into filaments. The clouds' vertical profile is
// Gaussian, so the log-normal peaks cannot put dense clouds far from the plane. The Local Bubble around the Sun is
// nearly empty; the closest clouds are the named ones drawn by the sky shader, and these turbulent clouds begin past
// 150 pc.
float disc_dust(vec3 p, float r, float arms, float fromSun, float smallestFeature) {
    float z = abs(p.z);
    if (z > 0.8) {
        return 0.0;
    }
    float radial = exp(-(r - 8.2) / 3.2) * smoothstep(1.5, 3.5, r);
    float diffuse = 0.25 * radial * exp(-z / 0.12) * smoothstep(0.06, 0.25, fromSun)
            * lognormal(turbulence(p + vec3(3.1, 7.7, 1.3), 1.0 / 0.5, smallestFeature, 4), 0.5);
    float clouds = 0.0;
    if (z < 0.3 && fromSun > 0.15) {
        // Real cloud complexes keep much of their contrast down to tens of parsecs (a column-density spectrum near
        // k^-2.8), so this field loses less strength per octave than the usual 60%. The dust also gathers in lanes a few
        // hundred parsecs across, threaded with finer strands.
        float density = lognormal(turbulence_with_gain(p + vec3(9.4, 2.2, 5.6), 1.0 / 0.3, smallestFeature, 10, 0.72), 1.8);
        float lanes = ridges(turbulence(p + vec3(1.9, 6.3, 8.8), 1.0 / 0.6, smallestFeature, 4), 0.35);
        float strands = ridges(turbulence(p + vec3(7.2, 4.4, 0.6), 1.0 / 0.12, smallestFeature, 8), 0.2);
        clouds = 0.6 * radial * (0.3 + 1.4 * arms) * exp(-0.5 * z * z / (0.085 * 0.085)) * smoothstep(0.15, 0.4, fromSun)
                * density * (0.15 + 0.5 * lanes + 0.35 * strands);
    }
    float centralZone = 12.0 * exp(-pow(r / 0.3, 2.0)) * exp(-z / 0.04);
    return diffuse + clouds + centralZone;
}

// --- Emission nebulae ---

// The large hydrogen nebulae that show to the eye or in wide photographs, from their catalogued positions: (l, b) in
// degrees, distance in kpc and angular radius in degrees; peak surface brightness (in units of the natural sky), axis
// ratio, tilt of the long axis (degrees, from increasing longitude toward north), and shape: 0 for a filled cloud, or the
// inner radius of a shell as a fraction of the outer one. The ray adds each nebula's light where it passes the
// nebula's distance, so dust in front of it dims and reddens it.
const int NEBULA_COUNT = 20;
const vec4 NEBULA_PLACE[NEBULA_COUNT] = vec4[](
    vec4(287.6, -0.8, 2.3, 1.0),     // Carina Nebula (NGC 3372)
    vec4(85.3, -0.6, 0.8, 1.3),      // North America and Pelican (NGC 7000, IC 5070)
    vec4(209.0, -19.4, 0.41, 0.35),  // Orion Nebula (M42)
    vec4(206.5, -1.6, 1.5, 0.65),    // Rosette Nebula (C49) around the cluster C50
    vec4(6.0, -1.2, 1.25, 0.4),      // Lagoon Nebula (M8)
    vec4(7.0, -0.25, 1.3, 0.15),     // Trifid Nebula (M20)
    vec4(16.95, 0.8, 1.7, 0.25),     // Eagle Nebula (M16)
    vec4(15.05, -0.67, 1.7, 0.15),   // Omega Nebula (M17)
    vec4(134.8, 0.94, 2.0, 0.6),     // Heart Nebula (IC 1805)
    vec4(137.2, 0.96, 2.0, 0.6),     // Soul Nebula (IC 1848)
    vec4(160.6, -12.05, 0.45, 1.25), // California Nebula (NGC 1499)
    vec4(99.3, 3.7, 0.9, 1.5),       // IC 1396
    vec4(74.0, -8.6, 0.73, 1.5),     // Veil Nebula, a supernova remnant's shell
    vec4(195.1, -12.0, 0.4, 4.0),    // Lambda Orionis ring (Sh2-264)
    vec4(206.4, -16.8, 0.4, 7.0),    // Barnard's Loop
    vec4(294.85, -1.65, 2.0, 0.5),   // Running Chicken Nebula (IC 2944)
    vec4(353.2, 0.9, 1.7, 0.4),      // NGC 6357
    vec4(351.1, 0.5, 1.7, 0.3),      // Cat's Paw Nebula (NGC 6334)
    vec4(6.3, 23.6, 0.11, 5.0),      // Sh2-27 around Zeta Ophiuchi
    vec4(258.0, -2.0, 0.45, 18.0)    // Gum Nebula
);
const vec4 NEBULA_SHAPE[NEBULA_COUNT] = vec4[](
    vec4(3.0, 0.85, 30.0, 0.0),
    vec4(0.8, 0.8, 10.0, 0.0),
    vec4(30.0, 0.85, 60.0, 0.0),
    vec4(0.5, 0.9, 0.0, 0.35),
    vec4(2.5, 0.5, 5.0, 0.0),
    vec4(1.5, 0.9, 0.0, 0.0),
    vec4(1.0, 0.8, 30.0, 0.0),
    vec4(3.0, 0.6, -20.0, 0.0),
    vec4(0.3, 0.85, 0.0, 0.5),
    vec4(0.25, 0.8, 0.0, 0.4),
    vec4(0.25, 0.3, -40.0, 0.0),
    vec4(0.25, 0.9, 0.0, 0.6),
    vec4(0.25, 0.9, 0.0, 0.85),
    vec4(0.1, 0.95, 0.0, 0.6),
    vec4(0.12, 0.8, 90.0, 0.8),
    vec4(0.4, 0.8, 0.0, 0.0),
    vec4(0.5, 0.8, 0.0, 0.0),
    vec4(0.5, 0.8, 0.0, 0.0),
    vec4(0.06, 0.9, 0.0, 0.0),
    vec4(0.04, 0.8, 0.0, 0.6)
);

// Surface brightness of a nebula toward dir, in units of the natural sky, before extinction.
float nebula_light(int index, vec3 dir, float smallestAngle) {
    vec4 place = NEBULA_PLACE[index];
    vec4 shape = NEBULA_SHAPE[index];
    vec3 centre = galactic_direction(place.x, place.y);
    float radius = radians(place.w);
    if (dot(dir, centre) < cos(1.6 * radius)) {
        return 0.0;
    }
    vec3 east = normalize(cross(vec3(0.0, 0.0, 1.0), centre));
    vec3 north = cross(centre, east);
    float tilt = radians(shape.z);
    vec3 major = cos(tilt) * east + sin(tilt) * north;
    vec3 minor = cross(centre, major);
    vec2 across = vec2(dot(dir, major), dot(dir, minor) / shape.y) / radius;
    float r = length(across);
    // Ragged edges, and gas gathered into filaments and knots on scales of a tenth of the nebula.
    vec3 q = dir / radius + float(index) * vec3(3.1, 1.7, 2.3);
    float smallest = smallestAngle / radius;
    r *= exp(0.25 * turbulence(q, 1.5, smallest, 3).x);
    float profile;
    if (shape.w > 0.0) {
        // A shell is brightest where the line of sight grazes it, just inside its outer edge.
        float inner = shape.w;
        profile = exp(-0.5 * pow((r - 0.5 * (1.0 + inner)) / (0.25 * (1.0 - inner) + 0.04), 2.0));
    } else {
        profile = exp(-2.5 * r * r) + 0.6 * exp(-25.0 * r * r);
    }
    float filaments = ridges(turbulence(q + vec3(5.3, 2.9, 7.1), 3.0, smallest, 6), 0.4);
    float knots = lognormal(turbulence(q + vec3(1.1, 8.3, 4.6), 5.0, smallest, 6), 0.4);
    return shape.x * profile * (0.35 + 0.65 * filaments) * knots * smoothstep(1.6, 1.2, r);
}

// --- The Magellanic Clouds ---

// Light of the Large and Small Magellanic Clouds toward dir, in units of the natural sky. The Large Cloud (V 0.9) is a
// nearly face-on disc with an off-centre bar and the Tarantula Nebula at the bar's north-east end; the Small Cloud
// (V 2.7) is elongated. Both are clumpy with star-forming regions.
vec3 magellanic_light(vec3 dir, float smallestAngle) {
    vec3 light = vec3(0.0);
    vec3 large = galactic_direction(280.47, -32.89);
    if (dot(dir, large) > cos(radians(9.0))) {
        vec3 east = normalize(cross(vec3(0.0, 0.0, 1.0), large));
        vec3 north = cross(large, east);
        // Disc major axis at position angle 170 degrees and the bar at 115, turned into the galactic frame.
        vec2 s = degrees(vec2(dot(dir, east), dot(dir, north)));
        vec2 discAxis = vec2(cos(radians(21.0)), sin(radians(21.0)));
        vec2 barAxis = vec2(cos(radians(76.0)), sin(radians(76.0)));
        float disc = exp(-length(vec2(dot(s, discAxis), dot(s, vec2(-discAxis.y, discAxis.x)) / 0.85)) / 1.6);
        vec2 fromBar = s - 0.4 * vec2(-barAxis.y, barAxis.x);
        float bar = exp(-0.5 * (pow(dot(fromBar, barAxis) / 1.7, 2.0) + pow(dot(fromBar, vec2(-barAxis.y, barAxis.x)) / 0.45, 2.0)));
        vec3 q = dir * 60.0;
        float clumps = lognormal(turbulence(q, 1.0, smallestAngle * 60.0, 6), 0.6);
        light += vec3(0.86, 0.92, 1.0) * (1.0 * disc + 2.0 * bar) * clumps;
        // The Tarantula Nebula (30 Doradus) and fainter star-forming regions.
        float tarantula = exp(-0.5 * pow(degrees(length(dir - galactic_direction(279.46, -31.68))) / 0.12, 2.0));
        float regions = smoothstep(2.0, 3.5, lognormal(turbulence(q + vec3(2.2, 7.1, 3.9), 2.0, smallestAngle * 60.0, 5), 0.8));
        light += vec3(1.0, 0.45, 0.55) * (4.0 * tarantula + 0.6 * regions * disc);
    }
    vec3 small = galactic_direction(302.81, -44.33);
    if (dot(dir, small) > cos(radians(5.0))) {
        vec3 east = normalize(cross(vec3(0.0, 0.0, 1.0), small));
        vec3 north = cross(small, east);
        // Body elongated at position angle 45 degrees.
        float tilt = radians(44.0);
        vec3 major = cos(tilt) * east + sin(tilt) * north;
        vec3 minor = cross(small, major);
        vec2 s = degrees(vec2(dot(dir, major), dot(dir, minor)));
        float body = exp(-0.5 * (pow(s.x / 1.0, 2.0) + pow(s.y / 0.45, 2.0)));
        float clumps = lognormal(turbulence(dir * 60.0 + vec3(4.4, 1.2, 9.9), 1.5, smallestAngle * 60.0, 6), 0.5);
        light += vec3(0.88, 0.92, 1.0) * 1.6 * body * clumps;
    }
    return light;
}

void main() {
    vec2 uv = gl_FragCoord.xy / BakeSize.xy;
    vec3 dir = galaxy_direction(uv);
    float texel = BakeSize.z * galaxy_texel_scale(asin(clamp(dir.z, -1.0, 1.0)));

    const int STEPS = 176;
    const float NEAR = 0.004;
    const float FAR = 30.0;
    float ratio = pow(FAR / NEAR, 1.0 / float(STEPS));
    float travelled = NEAR;
    vec3 light = vec3(0.0);
    vec3 unextinguished = vec3(0.0);
    vec3 depth = vec3(0.0);
    for (int i = 0; i < STEPS; i++) {
        float next = travelled * ratio;
        float stepLength = next - travelled;
        float mid = 0.5 * (travelled + next);
        vec3 p = SUN + dir * mid;
        float r = length(p.xy);
        // Every ray samples the same distances, so a step shows a thin slice of the structure at that distance; its
        // finest feature is set by the texel's angular size alone. Features stop at two texels, so the texture holds no
        // texel-to-texel noise that would show as blotches when magnified; the sky shader adds finer detail.
        float smallestFeature = mid * texel * 2.0;

        float arms = spiral_arms(p.xy, r);
        float tau = disc_dust(p, r, arms, mid, smallestFeature);
        vec3 stepDepth = tau * stepLength * REDDENING;
        vec3 transmission = exp(-(depth + 0.5 * stepDepth));

        // Star clouds: young stars clump log-normally (mean about 1) on scales of a hundred parsecs, and old stars are
        // spread a little unevenly too, which mottles the band. Nearby, these would span much of the sky; the few real
        // nearby associations show as resolved bright stars.
        float clumps = 1.0;
        float mottle = 1.0;
        if (abs(p.z) < 2.0 && r < 16.0) {
            float distant = smoothstep(0.4, 1.5, mid);
            clumps = mix(1.0, lognormal(turbulence(p + vec3(5.5, 1.1, 3.3), 1.0 / 0.25, smallestFeature, 5), 1.0), distant);
            mottle = mix(1.0, lognormal(turbulence(p + vec3(2.7, 8.4, 6.1), 1.0 / 0.15, smallestFeature, 6), 0.35), distant);
        }
        vec3 emitted = starlight(p, r, arms, clumps, mottle) * stepLength;
        // Hydrogen emission: small pink regions where young stars ionise gas in the arms.
        float hii = arms * exp(-abs(p.z) / 0.06) * smoothstep(2.5, 4.5, clumps) * stepLength;
        emitted += vec3(1.0, 0.32, 0.42) * 0.25 * hii;

        light += emitted * transmission;
        // Nebulae whose distance falls within this step. These named nebulae are all seen through at most about 1.5
        // magnitudes of dust, so the turbulent layer's chance clouds are not allowed to hide them.
        for (int n = 0; n < NEBULA_COUNT; n++) {
            float distance = NEBULA_PLACE[n].z;
            if (distance >= travelled && distance < next) {
                vec3 seen = exp(-min(depth + 0.5 * stepDepth, vec3(1.4) * REDDENING));
                vec3 nebula = vec3(1.0, 0.36, 0.46) * nebula_light(n, dir, 2.0 * texel);
                light += nebula * seen;
                unextinguished += nebula;
            }
        }
        unextinguished += emitted;
        depth += stepDepth;
        travelled = next;
        // Once everything behind is hidden by more than 9 magnitudes, nothing further shows.
        if (depth.g > 8.3) {
            break;
        }
    }
    // The Magellanic Clouds lie far beyond the Galaxy, behind all of its dust along the line.
    vec3 clouds = magellanic_light(dir, 2.0 * texel);
    light += clouds * exp(-depth);
    unextinguished += clouds;

    float effectiveDepth = log(max(unextinguished.g, 1.0e-9) / max(light.g, 1.0e-9));
    // A ray stopped by a dense cloud keeps only the little light in front of it, so its depth is the cloud's.
    if (depth.g > 8.3) {
        effectiveDepth = max(effectiveDepth, depth.g);
    }
    // Generated stars lie in front of much of the dust that dims the Milky Way's light (this share of its effective
    // depth) and behind most of the nearby named dark clouds (this share of theirs).
    const float GALAXY_DUST_SHARE = 0.6;
    const float NEARBY_DUST_SHARE = 0.6;
    float starDepth = GALAXY_DUST_SHARE * min(effectiveDepth, 8.0) + NEARBY_DUST_SHARE * dark_nebulae(dir, 8.0 * texel).a;
    fragColor = vec4(light, starDepth);
}
