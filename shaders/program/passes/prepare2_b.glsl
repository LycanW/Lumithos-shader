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
        uint first = OWNER_HEAD(idx);
        for (uint i = first; i != 0u; i = MOMENT_NEXT(i)) {
            float mass = uintBitsToFloat(MOMENT_MASS(i));
            if (mass <= 0.0) continue;
            uint src = MOMENT_SOURCE(i);
            uint back = MOMENT_BACK(i);
            if (back != PRIM_END) {
                PRIM_TRAVERSAL(src).x |= PRIM_HAS_REVERSE;
                PRIM_TRAVERSAL(back).x |= PRIM_HAS_REVERSE;
            }
            INTERVAL_DENSITY(dst) = MOMENT_PDF(i);
            appendInterval(dst,prefix,total,mass,src,back);
        }
        lightList.shapes[idx].z = floatBitsToUint(prefix);
    }
    binLight(voxel,head,idx,light.posAndPower.w,total);
}
