#include "/program/IrisBindings.glsl"
#include "/lib/lighting/EmitterScratch.glsl"
#include "/lib/lighting/EmitterBuild.glsl"
#include "/lib/scene/SceneGeo.glsl"
layout(local_size_x = 64) in;
const ivec3 workGroups = ivec3(64, 1, 1);

// Add at least one integer quantum to every nonempty interval. A large
// preceding flux cannot absorb a tiny source through float summation.
void appendInterval(inout uint dst, inout float prefix, float total, float flux, uint ref, uint back) {
    prefix += 1.0 + floor((flux/total)*4194304.0);
    EMITTER_TRI(dst) = uvec2(ref,floatBitsToUint(prefix));
    EMITTER_BACK(dst) = back;
    ++dst;
}

void main() {
    uint idx = gl_GlobalInvocationID.x;
    if (idx >= emitterCandidateCount()) return;
    uvec4 shape = lightList.shapes[idx];
    if (shape.x == 0u) return;
    SceneLight light = lightList.lights[idx];
    ivec3 voxel = ivec3(floor(light.posAndPower.xyz));
    uint head = surfacePool.surfaces[voxelLinearIndex(voxel)].primHead & PRIM_END;
    float total = light.colorAndMeta.w;
    if ((shape.x & EMITTER_CUBE) == 0u) {
        uint dst = shape.y;
        float prefix = 0.0;
        for (uint f = 0u; f < 6u; ++f) {
            float flux = uintBitsToFloat(MEASURED_FACE(idx,f));
            if (flux > 0.0) appendInterval(dst,prefix,total,flux,emitterFaceRef(f),PRIM_END);
        }
        for (uint id = head; id != PRIM_END; id = PRIM_TRAVERSAL(id).y) {
            uvec2 record = MEASURED_PRIM(id);
            if (record.x == 0u) continue;
            if (record.y != PRIM_END) {
                PRIM_TRAVERSAL(id).x |= PRIM_HAS_REVERSE;
                PRIM_TRAVERSAL(record.y).x |= PRIM_HAS_REVERSE;
            }
            appendInterval(dst,prefix,total,uintBitsToFloat(record.x),id,record.y);
        }
        lightList.shapes[idx].z = floatBitsToUint(prefix);
    }
    binLight(voxel,head,idx,light.posAndPower.w,total);
}
