// Measure both representations before assigning any CDF storage.
#include "/program/IrisBindings.glsl"
#include "/lib/core/Color.glsl"
#include "/lib/lighting/EmitterMeasure.glsl"
#include "/lib/lighting/EmitterScratch.glsl"
layout(local_size_x = 64) in;
const ivec3 workGroups = ivec3(64, 1, 1);

uint packFaceWeights(float faceFlux[6], uint emittingFaces) {
    float maxW = 0.0;
    for (uint f = 0u; f < 6u; ++f) {
        if ((emittingFaces & (1u << f)) != 0u) maxW = max(maxW, faceFlux[f]);
    }
    if (maxW <= 0.0) return 0u;
    uint packedWeights = 0u;
    for (uint f = 0u; f < 6u; ++f) {
        if ((emittingFaces & (1u << f)) == 0u) continue;
        uint q = uint(clamp(round(31.0 * faceFlux[f] / maxW), 1.0, 31.0));
        packedWeights |= q << (5u * f);
    }
    return packedWeights;
}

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

void main() {
    uint idx = gl_GlobalInvocationID.x;
    if (idx >= emitterCandidateCount()) return;
    lightList.pending[idx] = 0u;
    lightList.shapes[idx] = uvec4(0u);
    vec3 position = lightList.lights[idx].posAndPower.xyz;
    ivec3 voxel = ivec3(floor(position));
    uint slot = voxelLinearIndex(voxel);
    SurfaceVoxel sv = readSurface(slot);

    float faceFlux[6];
    uint mask = 0u;
    float unit = 0.0;
    float block = 0.0;
    vec3 rgb = vec3(0);
    for (uint f = 0u; f < 6u; ++f) {
        faceFlux[f] = 0.0;
        uint d = sv.face[f];
        if (d == 0u) continue;
        float level;
        vec4 m = measureFace(d,sv.tintAndSky,level);
        float flux = luma(m.rgb);
        if (flux <= 0.0) continue;
        mask |= 1u << f;
        faceFlux[f] = flux;
        storeFaceRadiance(idx, f, m.rgb);
        rgb += m.rgb;
        unit += m.a;
        block = max(block,level);
    }
    float cubeFlux = luma(rgb);
    float area = float(bitCount(mask));
    vec3 weighted = vec3(0.5)*cubeFlux;
    uint count = 0u;
    uint next = sv.primHead;
    while (next != PRIM_END) {
        uint id = next;
        ScenePrim pr = readScenePrimitive(id);
        next = pr.traversal.y;
        vec3 center;
        float surface;
        vec3 value = measurePrimitive(id,pr,center,surface);
        float mass = luma(value);
        MEASURED_PRIM(id) = uvec2(floatBitsToUint(mass),PRIM_END);
        if (mass <= 0.0) continue;
        rgb += value;
        weighted += center*mass;
        area += surface;
        block = max(block,unpackScenePrimEmission(pr.material.w));
        ++count;
    }
    float total = luma(rgb);
    if (!(total > 0.0)) {
        writeEmitterLight(idx,position,0.0,vec3(0),0.0);
        return;
    }
    uint flags = block == 0.0 ? EMITTER_MATERIAL_BIT : 0u;
    float reach = block > 0.0 ? block : sqrt(maxOf(rgb)*(count == 0u ? 2.0 : 4.0));
    reach = clamp(reach*LOCAL_LIGHT_MAX_REACH,4.0,LOCAL_LIGHT_MAX_REACH);
    if (count == 0u) {
        float mean = unit/area;
        vec3 color = block > 0.0 ? rgb/max(unit,1e-20) : rgb;
        writeEmitterLight(idx,position,reach,color,total);
        lightList.shapes[idx] = uvec4(flags | EMITTER_CUBE | mask,floatBitsToUint(total),
                                     packFaceWeights(faceFlux,mask),floatBitsToUint(mean));
        return;
    }

    // Coalesce exact opposite windings under a shared full-width pair.
    // The next link remains untouched for bounds and all trace consumers.
    for (uint i = sv.primHead; i != PRIM_END; i = PRIM_TRAVERSAL(i).y) {
        if (MEASURED_PRIM(i).x == 0u || !isSceneQuad(PRIM_TRAVERSAL(i).x)) continue;
        ScenePrim a = readScenePrimitive(i);
        for (uint j = a.traversal.y; j != PRIM_END; j = PRIM_TRAVERSAL(j).y) {
            if (MEASURED_PRIM(j).x == 0u || !reversedEmitterQuad(a,readScenePrimitive(j))) continue;
            float both = uintBitsToFloat(MEASURED_PRIM(i).x)+uintBitsToFloat(MEASURED_PRIM(j).x);
            MEASURED_PRIM(i) = uvec2(floatBitsToUint(both),j);
            MEASURED_PRIM(j).x = 0u;
            --count;
            break;
        }
    }
    for (uint f = 0u; f < 6u; ++f) MEASURED_FACE(idx,f) = floatBitsToUint(faceFlux[f]);
    count += uint(bitCount(mask));
    writeEmitterLight(idx,vec3(voxel)+clamp(weighted/total,vec3(0.02),vec3(0.98)),reach,rgb/area,total);
    lightList.shapes[idx] = uvec4(flags | count,0u,floatBitsToUint(total),floatBitsToUint(area));
}
