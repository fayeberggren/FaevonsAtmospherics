#ifndef FAEVONS_ATMOSPHERICS_STAR_IMAGE_GLSL
#define FAEVONS_ATMOSPHERICS_STAR_IMAGE_GLSL

// Star images are tiny squares, as Minecraft's own stars are, each turned at random: 0.9 pixels wide at 1080 lines
// (scaled with resolution), small enough that they do not look square.
const float STAR_SIZE = 0.9;

// Side of a star image in pixels for a screen of the given height, for a star of the given display intensity. Stars
// brighter than the display can show grow a little instead, up to twice the size, so the brightest stand out.
float star_side(float intensity, float screenHeight) {
    float scale = max(1.0, screenHeight / 1080.0);
    return STAR_SIZE * scale * min(1.0 + 0.35 * max(log2(max(intensity, 1.0e-6)), 0.0), 2.0);
}

// Share of a pixel covered by a square star image of the given side (pixels) whose centre lies `offset` pixels from the
// pixel's centre. The exact area is used, so a star keeps its brightness wherever it falls between pixels and does not
// shimmer as the view turns.
float square_coverage(vec2 offset, float side) {
    vec2 overlap = max(min(vec2(0.5), offset + 0.5 * side) - max(vec2(-0.5), offset - 0.5 * side), vec2(0.0));
    return overlap.x * overlap.y;
}

// The same for a square turned by `angle` radians: the offset is turned into the square's frame, which treats the pixel
// as turned with it; at these sizes the difference does not show.
float turned_square_coverage(vec2 offset, float side, float angle) {
    float c = cos(angle);
    float s = sin(angle);
    return square_coverage(vec2(c * offset.x + s * offset.y, c * offset.y - s * offset.x), side);
}

// Offset in pixels of a nearby point from this pixel, from the screen derivatives of the position (per pixel in x and y),
// by least squares, so stars drawn in a fragment shader are squares aligned with the screen.
vec2 pixel_offset(vec3 delta, vec3 perPixelX, vec3 perPixelY) {
    float xx = dot(perPixelX, perPixelX);
    float xy = dot(perPixelX, perPixelY);
    float yy = dot(perPixelY, perPixelY);
    vec2 projected = vec2(dot(delta, perPixelX), dot(delta, perPixelY));
    float determinant = max(xx * yy - xy * xy, 1.0e-30);
    return vec2(yy * projected.x - xy * projected.y, xx * projected.y - xy * projected.x) / determinant;
}

#endif
