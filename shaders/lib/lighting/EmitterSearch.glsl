// Search unresolved large charts with independent workgroups. A tile
// belongs to one partition. No lane waits for a different workgroup.
layout(local_size_x = 64) in;
const ivec3 workGroups = ivec3(4096,1,1);
#include "/lib/lighting/EmitterSupport.glsl"
#include "/lib/lighting/EmitterScratch.glsl"

void main() {
#ifdef REPACK_SUPPORT
    if (REPACK_MEASUREMENTS == 0u) return;
#endif
    uint n = SUPPORT_COUNT;
    if (n == 0u) return;
    uint g = gl_WorkGroupID.x;
    uint parts = max(SUPPORT_GROUPS/n,1u);
    uint part = g/n;
    if (part >= parts) return;
    for (uint j = g%n; j < n; j += SUPPORT_GROUPS) {
        uint i = supportSource(j);
        uint ref = MOMENT_SOURCE(i);
        EmitterDomain d;
        if ((ref & EMITTER_CUBE) != 0u) {
            uint slot = MOMENT_R(i);
            faceDomain(readSurfaceFace(slot,ref & 7u),surfacePool.surfaces[slot].tintAndSky,d);
        } else {
            primitiveDomain(ref,readScenePrimitive(ref),d);
        }
        barrier();
        vec4 bounds, value;
        bool present = findEmitterSupport(d,int(part),int(parts),bounds,value);
        if (gl_LocalInvocationIndex == 0u) {
            vec4 m = present ? supportIntegral(bounds,value,d.quad) : vec4(0);
            if (parts == 1u) {
                resolveSupport(i,m,bounds);
            } else {
                SUPPORT_PART(g,0u) = floatBitsToUint(m.xy);
                SUPPORT_PART(g,1u) = floatBitsToUint(m.zw);
                if (present) {
                    SUPPORT_PART(g,2u) = floatBitsToUint(bounds.xy);
                    SUPPORT_PART(g,3u) = floatBitsToUint(bounds.zw);
                }
            }
        }
        barrier();
    }
}
