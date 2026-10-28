#ifndef FAEVONS_ATMOSPHERICS_GALAXY_MAP_GLSL
#define FAEVONS_ATMOSPHERICS_GALAXY_MAP_GLSL

// The baked Milky Way covers the whole sky in galactic coordinates. Longitude maps linearly to u (u = l / 360);
// latitude maps through b = 90 * sinh(K (2v - 1)) / sinh(K), which packs texels near the plane where the detail is:
// with K = 2.18 a 2048-texel-high texture has texels of about 0.044 degrees at b = 0 and 0.2 degrees at the poles.
const float GALAXY_LATITUDE_K = 2.18;

vec2 galaxy_uv(vec3 g) {
    float l = atan(g.y, g.x);
    float b = degrees(asin(clamp(g.z, -1.0, 1.0)));
    float k = GALAXY_LATITUDE_K;
    return vec2(fract(l / 6.2831853), 0.5 + 0.5 * asinh(b / 90.0 * sinh(k)) / k);
}

vec3 galaxy_direction(vec2 uv) {
    float k = GALAXY_LATITUDE_K;
    float l = uv.x * 6.2831853;
    float b = radians(90.0 * sinh(k * (2.0 * uv.y - 1.0)) / sinh(k));
    return vec3(cos(b) * cos(l), cos(b) * sin(l), sin(b));
}

// Angular size (radians) of a texel's height at latitude b, relative to its size at b = 0.
float galaxy_texel_scale(float latitudeRadians) {
    float k = GALAXY_LATITUDE_K;
    float b = degrees(latitudeRadians) / 90.0 * sinh(k);
    return sqrt(1.0 + b * b);
}

// Unit vector toward galactic longitude and latitude in degrees (x: galactic centre, z: north galactic pole).
vec3 galactic_direction(float longitudeDegrees, float latitudeDegrees) {
    float l = radians(longitudeDegrees);
    float b = radians(latitudeDegrees);
    return vec3(cos(b) * cos(l), cos(b) * sin(l), sin(b));
}

// Offsets on the sky in degrees from a centre, along an axis tilted from increasing longitude toward north and across
// it. Valid for the few degrees around the centre that a single object covers.
vec2 sky_offset(vec3 g, vec3 centre, float tiltDegrees) {
    vec3 east = normalize(cross(vec3(0.0, 0.0, 1.0), centre));
    vec3 north = cross(centre, east);
    float tilt = radians(tiltDegrees);
    vec3 major = cos(tilt) * east + sin(tilt) * north;
    vec3 minor = cross(centre, major);
    return degrees(vec2(dot(g, major), dot(g, minor)));
}

// Interstellar extinction relative to V in the red, green and blue channels (about 600, 550 and 450 nm).
const vec3 REDDENING = vec3(0.82, 1.0, 1.25);

#endif
