#version 330
#extension GL_ARB_separate_shader_objects : require

// A triangle covering the whole target, from the vertex index alone; the fragment shader works from gl_FragCoord.
void main() {
    vec2 corner = vec2((gl_VertexIndex << 1) & 2, gl_VertexIndex & 2);
    gl_Position = vec4(corner * 2.0 - 1.0, 0.0, 1.0);
}
