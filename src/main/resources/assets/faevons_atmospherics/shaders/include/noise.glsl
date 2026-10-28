#ifndef FAEVONS_ATMOSPHERICS_NOISE_GLSL
#define FAEVONS_ATMOSPHERICS_NOISE_GLSL

float hash13(vec3 p) {
    p = fract(p * 0.1031);
    p += dot(p, p.zyx + 31.32);
    return fract((p.x + p.y) * p.z);
}

vec3 hash33(vec3 p) {
    p = fract(p * vec3(0.1031, 0.1030, 0.0973));
    p += dot(p, p.yxz + 33.33);
    return fract((p.xxy + p.yxx) * p.zyx) * 2.0 - 1.0;
}

// Gradient noise with a quintic fade, roughly 0 to 1 with mean 0.5. Unlike value noise it shows no blocky lattice.
float gradient_noise(vec3 p) {
    vec3 i = floor(p);
    vec3 f = fract(p);
    vec3 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    float n000 = dot(hash33(i), f);
    float n100 = dot(hash33(i + vec3(1.0, 0.0, 0.0)), f - vec3(1.0, 0.0, 0.0));
    float n010 = dot(hash33(i + vec3(0.0, 1.0, 0.0)), f - vec3(0.0, 1.0, 0.0));
    float n110 = dot(hash33(i + vec3(1.0, 1.0, 0.0)), f - vec3(1.0, 1.0, 0.0));
    float n001 = dot(hash33(i + vec3(0.0, 0.0, 1.0)), f - vec3(0.0, 0.0, 1.0));
    float n101 = dot(hash33(i + vec3(1.0, 0.0, 1.0)), f - vec3(1.0, 0.0, 1.0));
    float n011 = dot(hash33(i + vec3(0.0, 1.0, 1.0)), f - vec3(0.0, 1.0, 1.0));
    float n111 = dot(hash33(i + vec3(1.0, 1.0, 1.0)), f - vec3(1.0, 1.0, 1.0));
    float n = mix(mix(mix(n000, n100, u.x), mix(n010, n110, u.x), u.y), mix(mix(n001, n101, u.x), mix(n011, n111, u.x), u.y), u.z);
    return clamp(0.5 + 0.9 * n, 0.0, 1.0);
}

// Each octave is rotated so octave lattices never line up, which would show as straight streaks.
const mat3 OCTAVE_ROTATION = mat3(0.00, 0.80, 0.60, -0.80, 0.36, -0.48, -0.60, -0.48, 0.64);

// Zero-mean fractal noise scaled to unit variance when every octave is present, each octave `gain` as strong as the
// last. Octaves finer than the smallest feature that can be resolved (a texel or a pixel) are left out, the last one
// faded in, so unresolved structure averages away as it would over that area. Returns the value and the variance it
// actually has.
vec2 turbulence_with_gain(vec3 p, float baseFrequency, float smallestFeature, int maxOctaves, float gain) {
    float octaves = clamp(log2(1.0 / (smallestFeature * baseFrequency)) + 1.0, 0.0, float(maxOctaves));
    vec3 q = p * baseFrequency;
    float sum = 0.0;
    float variance = 0.0;
    float amplitude = 1.0;
    for (int i = 0; i < maxOctaves; i++) {
        float weight = clamp(octaves - float(i), 0.0, 1.0);
        if (weight <= 0.0) {
            break;
        }
        sum += weight * amplitude * (gradient_noise(q) - 0.5);
        variance += weight * weight * amplitude * amplitude;
        q = OCTAVE_ROTATION * q * 2.02 + vec3(1.7, 9.2, 4.1);
        amplitude *= gain;
    }
    // One octave of gradient_noise has a standard deviation of 0.171; the amplitudes squared sum to 1 / (1 - gain^2).
    float fullVariance = 1.0 / (1.0 - gain * gain);
    return vec2(sum / (0.171 * sqrt(fullVariance)), variance / fullVariance);
}

// The usual spectrum: each octave 60% as strong as the last.
vec2 turbulence(vec3 p, float baseFrequency, float smallestFeature, int maxOctaves) {
    return turbulence_with_gain(p, baseFrequency, smallestFeature, maxOctaves, 0.6);
}

// A log-normal field with mean 1 and the given spread (standard deviation of its logarithm with every octave present).
float lognormal(vec2 turbulence, float spread) {
    return exp(spread * turbulence.x - 0.5 * spread * spread * turbulence.y);
}

// Narrow ridges where a turbulence field crosses zero, with mean 1. A ray's slice through these sheets shows as
// filaments; unresolved octaves widen and soften them.
float ridges(vec2 turbulence, float width) {
    return exp(-0.5 * turbulence.x * turbulence.x / (width * width)) * sqrt(width * width + turbulence.y) / width;
}

#endif
