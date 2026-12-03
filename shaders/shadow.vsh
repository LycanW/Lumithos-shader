#version 430 compatibility

#include "/lib/ShadowVertex.glsl"

out vec3  vVoxelPos;
out vec2  vTexCoord;
out vec4  vColor;
out float vSkyLight;

void main() {
    readShadowVertex(vVoxelPos, vTexCoord, vSkyLight);
    vColor = gl_Color;
}
