#include "/lib/surface/Lightmap.glsl"
#include "/lib/frame/Projection.glsl"

#include "/lib/compat/DistantBlockLight.glsl"

uniform mat4 dhProjection;
out vec3 lodWorldPos;
out vec4 lodColor;
out vec2 lodLight;
flat out vec3 lodNormal;
flat out int lodMaterial;

void main() {
    vec4 view = gl_ModelViewMatrix * gl_Vertex;
    gl_Position = applyRenderScaleClip(dhProjection * view, true);
    lodWorldPos = viewToWorld(view.xyz);
    lodColor = gl_Color;
    lodNormal = normalize(mat3(gbufferModelViewInverse) * (gl_NormalMatrix * gl_Normal));
    // Convert DH's normalized texel centers back to the 0..240 coordinates
    // used by the native terrain before applying the pack's lightmap curve.
    vec2 nativeLight = (gl_MultiTexCoord1.xy * 16.0 - 0.5) * 16.0;
    lodLight = vec2(decodeLightmapChannel(nativeLight.x), decodeLightmapChannel(nativeLight.y));
    lodMaterial = dhMaterialId;
    #ifdef LOD_OPAQUE_PASS
        uint level = uint(round(clamp(nativeLight.x / 16.0, 0.0, 15.0)));
        // An exposed top can retain a torch's light even if DH omitted the
        // torch model. Do not turn a uniformly bright, tall side into a lamp.
        bool emitter = lodMaterial == DH_BLOCK_ILLUMINATED || lodMaterial == DH_BLOCK_LAVA;
        if (level >= 12u && (emitter || lodNormal.y > 0.75))
            storeLodLight(lodWorldPos, lodNormal, level);
    #endif
}
