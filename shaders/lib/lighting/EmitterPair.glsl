#ifndef LIB_EMITTER_PAIR_GLSL
#define LIB_EMITTER_PAIR_GLSL

// Test the reversed winding on the captured SNORM grid, including
// both anchors rather than the AABB of a rotated rectangle.
bool reversedEmitterQuad(ScenePrim a, ScenePrim b) {
    if (!isSceneQuad(a.traversal.x) || !isSceneQuad(b.traversal.x)) return false;
    if (any(notEqual(a.material, b.material))) return false;
    vec3 a0, ae, ad, b0, be, bd;
    unpackScenePrimGeo(a.geo, a.traversal.x, a0, ae, ad);
    unpackScenePrimGeo(b.geo, b.traversal.x, b0, be, bd);
    vec3 a2 = a0 + ad;
    vec3 b2 = b0 + bd;
    // Mirroring along the first edge or across it swaps each opposite corner pair.
    bool along = all(equal(ae, -be));
    if (!along && any(notEqual(ae, be))) return false;
    vec3 otherStart = along ? b0 : b2;
    vec3 otherEnd = along ? b2 : b0;
    vec3 delta = sceneSnorm(ae);
    vec3 err = max(abs(sceneSnorm(a0) + delta - sceneSnorm(otherStart)),
                   abs(sceneSnorm(a2) - delta - sceneSnorm(otherEnd)));
    vec3 na = cross(ae, ad);
    vec3 nb = cross(be, bd);
    float orientation = dot(na, nb);
    return all(equal(err,vec3(0))) && orientation < 0.0
        && orientation * orientation >= 0.99999 * dot(na, na) * dot(nb, nb);
}

// After the world-key scan, its first words are free. A lane owns
// both orientations of each bucket in its voxel. Key equality only
// locates candidates. The full geometry comparison decides a match.
#define PAIR_HEAD(light,bucket) CLAIM_OWNER(PAIR_BUCKETS*(light)+(bucket))

bool cornerBefore(ivec3 a, ivec3 b) {
    if (a.x != b.x) return a.x < b.x;
    return a.y != b.y ? a.y < b.y : a.z < b.z;
}

uint pairBucket(ScenePrim pr) {
    vec3 p,e,d;
    unpackScenePrimGeo(pr.geo,pr.traversal.x,p,e,d);
    ivec3 a = ivec3(sceneSnorm(p)), c = ivec3(sceneSnorm(p+d));
    ivec3 b = a + ivec3(sceneSnorm(e)), f = c - ivec3(sceneSnorm(e));
    ivec3 x = cornerBefore(a,c) ? a : c;
    ivec3 y = cornerBefore(b,f) ? b : f;
    uvec3 k = uvec3(a+c) ^ uvec3(x+y)*0x27d4eb2du ^ pr.material.xyz;
    uint h = k.x*0x9e3779b9u ^ k.y*0x85ebca6bu ^ k.z*0xc2b2ae35u ^ pr.material.w;
    h ^= h >> 16u;
    h *= 0x7feb352du;
    return ((h >> 24u) & (PAIR_BUCKETS-2u)) | uint(cornerBefore(x,y));
}

bool pairMeasurement(uint idx, uint i, ScenePrim pr) {
    uint k = pairBucket(pr);
    uint prev = 0u;
    for (uint j = PAIR_HEAD(idx,k^1u); j != 0u; j = MOMENT_CHAIN(j)) {
        if (!reversedEmitterQuad(pr,readScenePrimitive(MOMENT_SOURCE(j)))) {
            prev = j;
            continue;
        }
        if (prev == 0u) PAIR_HEAD(idx,k^1u) = MOMENT_CHAIN(j);
        else MOMENT_CHAIN(prev) = MOMENT_CHAIN(j);
        MOMENT_MASS(j) = floatBitsToUint(uintBitsToFloat(MOMENT_MASS(j)) + uintBitsToFloat(MOMENT_MASS(i)));
        MOMENT_BACK(j) = MOMENT_SOURCE(i);
        MOMENT_MASS(i) = 0u;
        return true;
    }
    MOMENT_CHAIN(i) = PAIR_HEAD(idx,k);
    PAIR_HEAD(idx,k) = i;
    return false;
}

#endif
