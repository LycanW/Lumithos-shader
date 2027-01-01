#ifndef LUMI_SOURCE_SELECTION_GLSL
#define LUMI_SOURCE_SELECTION_GLSL

#include "/lib/scene/SourceBudget.glsl"

uint budgetTerrain() { return terrainPrimitiveCapacity(); }
uint budgetWide() { return WIDE_RECORDS; }
uint budgetFaces() { return FACE_RECORDS; }
#ifdef ENTITY_REFLECTIONS_ENABLED
uint budgetEntities() { return MAX_ENTITY_PRIMITIVES; }
uint budgetTexels() { return ENTITY_TEXEL_CAPACITY; }
#endif

uint domain;
uint heapBase;
#define SOURCE_ORDER(i) scratch.rows[heapBase + (i)].x

int compareWords(uvec4 a, uvec4 b) {
    for (int i = 0; i < 4; ++i)
        if (a[i] != b[i]) return a[i] < b[i] ? -1 : 1;
    return 0;
}

// Compare the same local geometry that publication exposes. Neither the
// temporary link count nor the allocation address is part of the key.
uvec4 sourceGeometryKey(uvec4 geo, uint bits, uint cell) {
    uvec3 origin = geo.xyz;
    if (sharedGeometry(bits)) origin = localSourceOrigin(uintBitsToFloat(origin), sceneCell(cell));
    return uvec4(origin, sourceFlags(bits));
}

// Resolve ties using all captured values. Link offsets, patch addresses,
// allocation order and the number of cells do not participate.
int compareSource(uint a, uint b) {
    uvec4 ha = PRIM_TRAVERSAL(a), hb = PRIM_TRAVERSAL(b);
    uint ca = ha.y & SOURCE_CELL, cb = hb.y & SOURCE_CELL;
    if (ca != cb) return ca < cb ? -1 : 1;
    uvec4 ga = PRIM_GEO(a), gb = PRIM_GEO(b);
    uvec4 ma = PRIM_MATERIAL(a), mb = PRIM_MATERIAL(b);
    int c = compareWords(sourceGeometryKey(ga,ha.x,ca), sourceGeometryKey(gb,hb.x,cb));
    if (c != 0) return c;
    c = compareWords(uvec4(ma.w,ha.z,0u,0u),uvec4(mb.w,hb.z,0u,0u));
    if (c != 0) return c;
    if (!sharedGeometry(ha.x)) return compareWords(uvec4(ga.w,ma.xyz),uvec4(gb.w,mb.xyz));
    for (uint k = 0u; k < WIDE_STRIDE; ++k) {
        c = compareWords(WIDE_DATA(ga.w,k), WIDE_DATA(gb.w,k));
        if (c != 0) return c;
    }
#ifdef ENTITY_REFLECTIONS_ENABLED
    if (domain == SOURCE_ORDERED_ENTITIES) {
        a -= terrainPrimitiveCapacity();
        b -= terrainPrimitiveCapacity();
        return compareEntityPatches(a, b);
    }
#endif
    return 0;
}

bool sourceBefore(uint a, uint b) {
    if (domain == SOURCE_ORDERED_FACES) {
        a -= PRIM_END;
        b -= PRIM_END;
        uint ca = FACE_DATA(a,2u).x & SOURCE_CELL;
        uint cb = FACE_DATA(b,2u).x & SOURCE_CELL;
        if (ca != cb) return ca < cb;
        for (int i = 2; i >= 0; --i) {
            int c = compareWords(FACE_DATA(a,uint(i)), FACE_DATA(b,uint(i)));
            if (c != 0) return c < 0;
        }
        return false;
    }
    int c = compareSource(a,b);
    if (c != 0) return c < 0;
    uint pa = PRIM_TRAVERSAL(a).y & SOURCE_PAIR;
    uint pb = PRIM_TRAVERSAL(b).y & SOURCE_PAIR;
    if (pa != pb) return pa < pb;
    return pa != 0u && compareSource(a+1u,b+1u) < 0;
}

uvec3 sourceCost(uint id) {
    if (domain == SOURCE_ORDERED_FACES) return uvec3(1u,0u,0u);
    uvec4 h = PRIM_TRAVERSAL(id);
    uint n = sourceLinks(h.x);
#ifdef ENTITY_REFLECTIONS_ENABLED
    if (domain == SOURCE_ORDERED_ENTITIES) return uvec3(n,entityPatchArea(id - terrainPrimitiveCapacity()),0u);
#endif
    uint ext = uint(sharedGeometry(h.x));
    if ((h.y & SOURCE_PAIR) != 0u) {
        uint bits = PRIM_TRAVERSAL(id+1u).x;
        n += sourceLinks(bits);
        ext += uint(sharedGeometry(bits));
    }
    return uvec3(n,0u,ext);
}

void decideSource(uint id, bool keep) {
    if (!keep) {
        ++primPool.refused;
        return;
    }
    scratch.rows[id].y = 0u;
    if (domain != SOURCE_ORDERED_FACES && (PRIM_TRAVERSAL(id).y & SOURCE_PAIR) != 0u)
        scratch.rows[id+1u].y = 0u;
}

#include "/lib/scene/SceneAdmission.glsl"

#endif
