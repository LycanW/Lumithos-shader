#ifndef LIB_EMITTER_SCRATCH_GLSL
#define LIB_EMITTER_SCRATCH_GLSL
#include "/lib/lighting/EmitterStorage.glsl"

#define LUMI_SCRATCH_LIGHT_MEASUREMENTS
#include "/lib/scene/SceneScratch.glsl"

// compactRawIdx is not live until prepare2_c. The first 512 words
// preserve the coarse bucket offsets while the fine counts are scanned.
const uint PAIR_BUCKETS = 128u;
#define OWNER_HEAD(i) CLAIM_OWNER(PAIR_BUCKETS*MAX_SCENE_LIGHTS + (i))
#define SUPPORT_COUNT lightList.compactRawIdx[518]
#define COARSE_COUNT lightList.compactRawIdx[517]
#define COARSE_BASE(i) lightList.compactRawIdx[i]
#define MEASURED_COUNT lightList.compactRawIdx[512]
#define MASK_CURSOR lightList.compactRawIdx[513]
#define MASK_OVERFLOW lightList.compactRawIdx[514]
#define REPACK_MEASUREMENTS lightList.compactRawIdx[515]
#define MEASURE_OVERFLOW lightList.compactRawIdx[516]
#define CLAIM_OWNER(i) emitScratch.words[i]

// Positive surfaces form one list per owner. Zero ends a list. Preserve
// the source and its actual sampling density through interval publication.
// The accumulator fields become pairing scratch once the light is built.
const uint MOMENT_WORDS = 10u;
const uint MOMENT_CAPACITY = TOTAL_VOXELS / MOMENT_WORDS;
const uint MOMENT_SPILL = MOMENT_CAPACITY + 1u;
#define MOMENT(i,k) emitScratch.words[TOTAL_VOXELS + ((i)-1u)*MOMENT_WORDS + (k)]
#define MOMENT_NEXT(i)     MOMENT(i,0u)
#define MOMENT_SOURCE(i)   MOMENT(i,1u)
#define MOMENT_PDF(i)      MOMENT(i,2u)
#define MOMENT_R(i)        MOMENT(i,3u)
#define MOMENT_G(i)        MOMENT(i,4u)
#define MOMENT_B(i)        MOMENT(i,5u)
#define MOMENT_UNIT(i)     MOMENT(i,6u)
#define MOMENT_AREA(i)     MOMENT(i,7u)
#define MOMENT_CENTER(i)   MOMENT(i,8u)
#define MOMENT_BACK(i)     MOMENT(i,9u)
#define MOMENT_MASS(i)     MOMENT_R(i)
#define MOMENT_CHAIN(i)    MOMENT_G(i)

// Empty large charts need a finer test before they can be admitted.
// These slots cease to be live at prepare2_b. The work list covers every
// measurement row; the first 65536 CDF pairs still hold world claim bits.
const uint SUPPORT_GROUPS = 4096u;
void queueSupport(uint i, uint slot) {
    MOMENT_R(i) = slot;
    uint j = atomicAdd(SUPPORT_COUNT, 1u);
    if (j < MAX_EMITTER_TRIANGLES) EMITTER_BACK(j) = i;
    else INTERVAL_DENSITY(j-MAX_EMITTER_TRIANGLES) = i;
}

uint supportSource(uint j) {
    if (j < MAX_EMITTER_TRIANGLES) return EMITTER_BACK(j);
    return INTERVAL_DENSITY(j-MAX_EMITTER_TRIANGLES);
}

#define SUPPORT_PART(g,k) EMITTER_TRI(65536u + 4u*(g) + (k))

uint reserveDensity(uint pairs) {
    uint offset = atomicAdd(MASK_CURSOR,pairs);
    if (offset < EMITTER_MASK_PAIRS && pairs <= EMITTER_MASK_PAIRS-offset) return offset;
    atomicAdd(MASK_OVERFLOW,1u);
    return 0u;
}

uint storeSupport(vec4 rect) {
    uint pdf = reserveDensity(3u);
    if (pdf != 0u) {
        MASK_PAIR(pdf) = uvec2(0u);
        MASK_PAIR(pdf+1u) = floatBitsToUint(rect.xy);
        MASK_PAIR(pdf+2u) = floatBitsToUint(rect.zw);
    }
    return pdf;
}

vec4 supportIntegral(vec4 rect, vec4 value, bool quad) {
    vec2 extent = rect.zw-rect.xy;
    return value * (extent.x*extent.y * (quad ? 1.0 : 2.0));
}

void resolveSupport(uint i, vec4 m, vec4 rect) {
    float area = uintBitsToFloat(MOMENT_AREA(i));
    MOMENT_UNIT(i) = floatBitsToUint(m.a);
    MOMENT_R(i) = floatBitsToUint(m.r*area);
    MOMENT_G(i) = floatBitsToUint(m.g*area);
    MOMENT_B(i) = floatBitsToUint(m.b*area);
    if (m.a > 0.0) MOMENT_PDF(i) = storeSupport(rect);
}

uint emitterPartCount(uvec4 shape) {
    return (shape.x & EMITTER_CUBE) == 0u ? shape.x & 0x00ffffffu : 0u;
}
#endif
