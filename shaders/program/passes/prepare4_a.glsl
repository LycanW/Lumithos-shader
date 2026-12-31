// Each accepted emitter gets one lane. Cull on its own reach before tracing.
#define LUMI_READONLY_REFLECTION_GEOMETRY
#define LUMI_OPAQUE_TERRAIN_TRACE
#include "/lib/EmitterSampling.glsl"
#define WRITE_FRAME_ATLAS
#include "/fx/lib/FrameAtlas.glsl"

layout(local_size_x = CAMERA_BATCH) in;
const ivec3 workGroups = ivec3(32, 1, 1); // MAX_SCENE_LIGHTS / 128
shared vec3 partial[6][CAMERA_BATCH];

void accumulateAxes(vec3 dir, vec3 flux, inout vec3 axes[6]) {
    if (dir.x > 0.0) axes[0] += flux * dir.x; else axes[1] += flux * (-dir.x);
    if (dir.y > 0.0) axes[2] += flux * dir.y; else axes[3] += flux * (-dir.y);
    if (dir.z > 0.0) axes[4] += flux * dir.z; else axes[5] += flux * (-dir.z);
}

float cameraEmitterGeometry(float emitterCos, float d2) {
    return emitterCos * INV_PI / max(d2, 0.35);
}

void evalCameraDirectLight(uint idx, vec3 vPos, inout vec3 directAxis[6]) {
    SceneLight light = lightList.lights[idx];
    float share = cameraLightShare(light, vPos);
    if (share <= 0.0) return;

    uvec4 shape = lightList.shapes[idx];
    if ((shape.x & 0x00FFFFFFu) == 0u) return;
    ivec3 voxel = ivec3(floor(light.posAndPower.xyz));

    // Integrate front-facing cube faces and four stratified irregular surface samples.
    // Both use the same endpoint for visibility, geometry and the six irradiance axes.
    bool cube = (shape.x & EMITTER_CUBE) != 0u;
    uint samples = cube ? frontEmitterFaces(shape.x & 63u, vPos - vec3(voxel)) : 15u;
    vec3 faceEmission = vec3(0.0);
    if (cube) {
        float emitFaceCount = max(float(bitCount(shape.x & 63u)), 1.0);
        float avgUnitEmit = uintBitsToFloat(shape.w);
        faceEmission = ((shape.x & EMITTER_MATERIAL_BIT) != 0u)
            ? (light.colorAndMeta.rgb * (EMISSIVE_SCALE / emitFaceCount))
            : (light.colorAndMeta.rgb * (avgUnitEmit * EMISSIVE_SCALE));
    }
    while (samples != 0u) {
        uint index = uint(findLSB(samples));
        samples &= samples - 1u;
        vec3 delta, normal, power;
        uint target = PRIM_END;
        if (cube) {
            normal = faceIndexToNormal(index);
            delta = vec3(voxel) + 0.5 + 0.5 * normal - vPos;
            power = faceEmission;
        } else {
            float s = float(index) + 0.5;
            EmitterSample pt = sampleEmitterPrimitive(shape, vec3(voxel), vPos, vec2(s * 0.25, fract(s * 0.61803399)));
            if (pt.inverseAreaPdf <= 0.0) continue;
            vec3 albedo;
            float emission;
            if (!evaluateEmitterMaterial(pt, CAMERA_PROBE_LOD, textureSize(lumiSpecAtlas, 0), albedo, emission)) continue;
            delta = pt.position - vPos;
            normal = pt.normal;
            target = pt.primitive;
            power = albedo * (emission * EMISSIVE_SCALE * pt.inverseAreaPdf * 0.25);
        }
        float d2 = dot(delta, delta);
        if (d2 <= 1e-6) continue;
        float dist = sqrt(d2);
        vec3 dir = delta / dist;
        float emitterCos = dot(normal, -dir);
        if (!cube) emitterCos = abs(emitterCos);
        if (emitterCos <= 0.0) continue;
        vec3 vis = traceVisibility(vPos, dir, dist, CAMERA_PROBE_LOD, target);
        if (maxOf(vis) <= 1e-4) continue;
        float geom = cameraEmitterGeometry(emitterCos, d2);
        accumulateAxes(dir, power * vis * (geom * share), directAxis);
    }
}

void main() {
    uint group = gl_WorkGroupID.x;
    uint lane = gl_LocalInvocationIndex;
    uint count = EMITTER_SET_SIZE;
    if (group * gl_WorkGroupSize.x >= count) return;

    vec3 axes[6];
    for (int a = 0; a < 6; ++a) axes[a] = vec3(0.0);
    uint index = gl_GlobalInvocationID.x;
    if (index < count) {
        evalCameraDirectLight(lightList.compactRawIdx[index], worldToVoxelPos(vec3(0.0)), axes);
    }
    for (int a = 0; a < 6; ++a) partial[a][lane] = axes[a];
    barrier();

    if (lane < 6u) {
        vec3 total = vec3(0.0);
        for (uint i = 0u; i < CAMERA_BATCH; ++i) total += partial[lane][i];
        imageStore(exposureImg, cameraPartialCoord(group, lane), vec4(total, 0.0));
    }
}
