// Measure both representations before assigning any CDF storage.
#include "/program/IrisBindings.glsl"
#include "/lib/core/Color.glsl"
#include "/lib/lighting/EmitterGeometry.glsl"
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

#include "/lib/lighting/EmitterPair.glsl"

void main() {
    uint idx = gl_GlobalInvocationID.x;
    if (idx >= emitterCandidateCount()) return;
    uint first = lightList.shapes[idx].y;
    lightList.pending[idx] = 0u;
    vec3 position = lightList.lights[idx].posAndPower.xyz;
    lightList.shapes[idx] = uvec4(0u);
    if (first == 0u || first == MOMENT_SPILL) {
        writeEmitterLight(idx,position,0.0,vec3(0),0.0);
        return;
    }
    // Keep the chain until prepare2_b has written the global CDF.
    OWNER_HEAD(idx) = first;
    float faceFlux[6];
    uint mask = 0u, count = 0u;
    float unit = 0.0, block = 0.0, area = 0.0;
    vec3 rgb = vec3(0), weighted = vec3(0);
    bool initialized = false;
    for (uint i = first; i != 0u; i = MOMENT_NEXT(i)) {
        if (MOMENT_UNIT(i) == 0u) continue;
        uint src = MOMENT_SOURCE(i);
        vec3 value = uintBitsToFloat(uvec3(MOMENT_R(i),MOMENT_G(i),MOMENT_B(i)));
        float mass = luma(value);
        vec4 centre = unpackUnorm4x8(MOMENT_CENTER(i));
        rgb += value;
        area += uintBitsToFloat(MOMENT_AREA(i));
        block = max(block,centre.w);
        MOMENT_MASS(i) = floatBitsToUint(mass);
        if ((src & EMITTER_CUBE) != 0u) {
            uint f = src & 7u;
            mask |= 1u << f;
            faceFlux[f] = mass;
            storeFaceRadiance(idx,f,value,MOMENT_PDF(i));
            unit += uintBitsToFloat(MOMENT_UNIT(i));
            weighted += vec3(0.5)*mass;
        } else {
            weighted += centre.xyz*mass;
            uint bits = PRIM_TRAVERSAL(src).x;
            if (isSceneQuad(bits) && !sharedGeometry(bits)) {
                if (!initialized) {
                    for (uint k = 0u; k < PAIR_BUCKETS; ++k) PAIR_HEAD(idx,k) = 0u;
                    initialized = true;
                }
                if (pairMeasurement(idx,i,readScenePrimitive(src))) continue;
            }
            ++count;
        }
    }
    float total = luma(rgb);
    if (total <= 0.0) {
        writeEmitterLight(idx,position,0.0,vec3(0),0.0);
        return;
    }
    uint flags = block == 0.0 ? EMITTER_MATERIAL_BIT : 0u;
    float reach = block > 0.0 ? block : sqrt(maxOf(rgb)*(count == 0u ? 2.0 : 4.0));
    reach = clamp(reach*LOCAL_LIGHT_MAX_REACH,4.0,LOCAL_LIGHT_MAX_REACH);
    if (count == 0u) {
        vec3 color = block > 0.0 ? rgb/max(unit,1e-20) : rgb;
        writeEmitterLight(idx,position,reach,color,total);
        lightList.shapes[idx] = uvec4(flags|EMITTER_CUBE|mask,floatBitsToUint(total),
                                     packFaceWeights(faceFlux,mask),floatBitsToUint(unit/area));
    } else {
        count += uint(bitCount(mask));
        writeEmitterLight(idx,floor(position)+clamp(weighted/total,vec3(0.02),vec3(0.98)),reach,rgb/area,total);
        lightList.shapes[idx] = uvec4(flags | count,0u,floatBitsToUint(total),floatBitsToUint(area));
    }
}
