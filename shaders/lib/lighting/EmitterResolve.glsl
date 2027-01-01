// Read partition results in a fixed order. The first nonempty partition
// supplies an interior proposal; the uniform component covers the rest.
layout(local_size_x = 64) in;
const ivec3 workGroups = ivec3(32,1,1);
#include "/lib/lighting/EmitterScratch.glsl"

void main() {
#ifdef REPACK_SUPPORT
    if (REPACK_MEASUREMENTS == 0u) return;
#endif
    uint n = SUPPORT_COUNT;
    uint j = gl_GlobalInvocationID.x;
    if (j >= n || n > SUPPORT_GROUPS/2u) return;
    uint end = (SUPPORT_GROUPS/n)*n;
    vec4 m = vec4(0), rect = vec4(0);
    for (uint k = j; k < end; k += n) {
        if (SUPPORT_PART(k,1u).y == 0u) continue;
        m = uintBitsToFloat(uvec4(SUPPORT_PART(k,0u),SUPPORT_PART(k,1u)));
        rect = uintBitsToFloat(uvec4(SUPPORT_PART(k,2u),SUPPORT_PART(k,3u)));
        break;
    }
    resolveSupport(supportSource(j),m,rect);
}
