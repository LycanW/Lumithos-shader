#include "/lib/surface/Lightmap.glsl"
#include "/lib/frame/ShadowProjection.glsl"

void readShadowVertex(out vec3 voxelPos, out vec2 texCoord, out float skyLight) {
    vec3 viewPos = (gl_ModelViewMatrix * gl_Vertex).xyz;
    voxelPos = worldToVoxelPos((shadowModelViewInverse * vec4(viewPos, 1.0)).xyz);
    vec4 clipPos = gl_ProjectionMatrix * vec4(viewPos, 1.0);
    clipPos.xy = distortShadowXY(clipPos.xy);
    clipPos.z *= 0.5;
    gl_Position = clipPos;

    texCoord = (gl_TextureMatrix[0] * gl_MultiTexCoord0).xy;
    skyLight = decodeLightmapChannel(gl_MultiTexCoord1.y);
}
