#ifndef LIB_EMITTER_MEASURE_GLSL
#define LIB_EMITTER_MEASURE_GLSL
#include "/lib/core/Color.glsl"
#include "/lib/lighting/EmitterGeometry.glsl"
#include "/lib/lighting/EmitterSupport.glsl"
#include "/lib/lighting/EmitterScratch.glsl"
#include "/lib/lighting/EmitterScan.glsl"

// The complete mask is resolved before arena allocation. Fully luminous
// surfaces need no storage. A missing mask only changes the proposal to
// uniform; the pointwise evaluator and its reverse still agree.
shared uint coverage[MASK_WORDS];
shared vec4 partialRadiance[64];
shared uint densityAddress;
shared uint ownerSlot;
shared uint ownerFirst;
shared uint ownerLast;

vec2 emitterGridPoint(uint id, uvec2 size, bool quad) {
    uvec2 xy = uvec2(id%size.x,id/size.x);
    // Use an interior point in a triangle straddling the grid diagonal.
    float o = !quad && xy.x+xy.y+1u == size.x ? 1.0/3.0 : 0.5;
    return foldEmitterPoint((vec2(xy)+o)/vec2(size),!quad);
}

// A workgroup owns a surface. Resolve a 32-bit coverage word locally
// on larger maps. Small maps use the full group for the first texels.
vec4 measureDomain(EmitterDomain d, out uint pdf) {
    uint lane = gl_LocalInvocationIndex;
    ivec2 specSize = textureSize(lumiSpecAtlas,0);
    uint count = d.size.x*d.size.y;
    uint words = (count+31u)>>5u;
    vec4 sum = vec4(0);
    if (words < 64u) {
        if (lane < words) coverage[lane] = 0u;
        barrier();
        for (uint t = lane; t < count; t += 64u) {
            vec4 m = emitterPoint(d,emitterGridPoint(t,d.size,d.quad),specSize);
            if (m.a > 0.0) atomicOr(coverage[t>>5u],1u<<(t&31u));
            sum += m;
        }
    } else {
        for (uint w = lane; w < words; w += 64u) {
            uint bits = 0u;
            uint start = 32u*w;
            uint end = min(start+32u,count);
            for (uint t = start; t < end; ++t) {
                vec4 m = emitterPoint(d,emitterGridPoint(t,d.size,d.quad),specSize);
                if (m.a > 0.0) bits |= 1u<<(t&31u);
                sum += m;
            }
            coverage[w] = bits;
        }
    }
    partialRadiance[lane] = sum;
    barrier();
    for (uint stride = 32u; stride != 0u; stride >>= 1u) {
        if (lane < stride) partialRadiance[lane] += partialRadiance[lane+stride];
        barrier();
    }
    vec4 integral = partialRadiance[0]/float(count);
    pdf = 0u;
    if (integral.a <= 0.0) {
        // Lattice probes may all miss a genuine sub-texel emitter.
        if (d.tiled) return vec4(0,0,0,-1);
        vec4 rect, value;
        if (!findEmitterSupport(d,0,1,rect,value)) return vec4(0);
        if (lane == 0u) pdf = storeSupport(rect);
        return supportIntegral(rect,value,d.quad);
    }

    uint span = (words+63u)>>6u;
    uint start = lane * span, end = min(start+span,words);
    uint positives = 0u;
    for (uint w = start; w < end; ++w) positives += uint(bitCount(coverage[w]));
    uint prefix = emitterExclusiveScan(positives);
    uint total = emitterScanTotal();
    if (total == count) return integral;
    if (lane == 0u) {
        densityAddress = reserveDensity(1u+words);
        if (densityAddress != 0u) MASK_PAIR(densityAddress) = uvec2(d.size.x | (d.size.y<<16u),total);
    }
    barrier();
    pdf = densityAddress;
    if (pdf != 0u) {
        for (uint w = start; w < end; ++w) {
            uint bits = coverage[w];
            prefix += uint(bitCount(bits));
            MASK_PAIR(pdf+1u+w) = uvec2(bits,prefix);
        }
    }
    return integral;
}

// Positive and unresolved sources enter the arena. Other cells cost one
// scratch word, regardless of how many non-emissive triangles pass through.
void appendMeasurement(uint source, vec4 m, float block, vec3 center, float area, uint pdf) {
    uint i = atomicAdd(MEASURED_COUNT,1u)+1u;
    if (i > MOMENT_CAPACITY) {
        ownerFirst = MOMENT_SPILL;
        atomicAdd(MEASURE_OVERFLOW,1u);
        return;
    }
    if (ownerFirst == 0u) ownerFirst = i;
    else MOMENT_NEXT(ownerLast) = i;
    ownerLast = i;
    MOMENT_NEXT(i) = 0u;
    MOMENT_SOURCE(i) = source;
    MOMENT_PDF(i) = pdf;
    MOMENT_R(i) = floatBitsToUint(m.r*area);
    MOMENT_G(i) = floatBitsToUint(m.g*area);
    MOMENT_B(i) = floatBitsToUint(m.b*area);
    MOMENT_UNIT(i) = floatBitsToUint(m.a);
    MOMENT_AREA(i) = floatBitsToUint(area);
    MOMENT_CENTER(i) = packUnorm4x8(vec4(clamp(center,vec3(0.02),vec3(0.98)),block));
    MOMENT_BACK(i) = PRIM_END;
    if (m.a < 0.0) queueSupport(i,ownerSlot);
}

void measureOwner(uint rank, bool repack) {
    uint lane = gl_LocalInvocationIndex;
    if (lane == 0u) {
        ownerFirst = 0u;
        ownerLast = 0u;
        ownerSlot = repack ? voxelLinearIndex(ivec3(lightList.lights[rank].posAndPower.xyz)) : CLAIM_OWNER(rank);
    }
    barrier();
    uint slot = ownerSlot;
    SurfaceVoxel sv = readSurface(slot);
    uint cur = sv.primHead;
    uint face = 0u;
    while (face < 6u || cur != PRIM_END) {
        EmitterDomain d;
        uint source;
        vec3 center = vec3(0.5);
        float area = 1.0;
        if (face < 6u) {
            source = emitterFaceRef(face);
            uint desc = sv.face[face++];
            if (desc == 0u || !faceDomain(desc,sv.tintAndSky,d)) continue;
        } else {
            source = cur;
            ScenePrim pr = readScenePrimitive(cur);
            cur = pr.traversal.y;
            if (!primitiveDomain(source,pr,d)) continue;
            vec3 p,e,f;
            unpackScenePrimGeo(pr.geo,pr.traversal.x,p,e,f);
            area = emitterPrimitiveArea(length(cross(e,f)),d.quad);
            if (area <= 0.0) continue;
            center = p+(d.quad ? f*0.5 : (e+f)/3.0);
        }
        uint pdf;
        vec4 m = measureDomain(d,pdf);
        if (lane == 0u && (m.a < 0.0 || luma(m.rgb) > 0.0)) appendMeasurement(source,m,d.block,center,area,pdf);
        barrier();
    }
    if (lane == 0u) {
        if (repack || lightList.lightCount <= MAX_SCENE_LIGHTS) {
            lightList.lights[rank].posAndPower = vec4(vec3(sceneCell(slot))+0.5,0.0);
            lightList.shapes[rank].y = ownerFirst;
        } else CLAIM_OWNER(rank) = ownerFirst;
    }
    barrier();
}
#endif
