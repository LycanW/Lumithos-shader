
#include "/program/IrisBindings.glsl"
#include "/lib/scene/ShadowVertex.glsl"

out vec3  vVoxelPos;
out vec2  vTexCoord;
out vec4  vColor;
out float vSkyLight;

void main() {
    readShadowVertex(vVoxelPos, vTexCoord, vSkyLight);
    vColor = gl_Color;
}
