// Fast path dispatches one invocation and touches only the count header.
// Sorting and hole reuse are confined to an overfull resource domain.
#define SELECT_SCENE_SOURCES
#include "/lib/SourceBudget.glsl"

layout(local_size_x = 1) in;
const ivec3 workGroups = ivec3(1, 1, 1);

uint budgetTerrain() { return terrainPrimitiveCapacity(); }
uint budgetWide() { return WIDE_RECORDS; }
uint budgetFaces() { return FACE_RECORDS; }
#ifdef ENTITY_REFLECTIONS_ENABLED
uint budgetEntities() { return MAX_ENTITY_PRIMITIVES; }
uint budgetTexels() { return ENTITY_TEXEL_CAPACITY; }
#endif

uint domain;
uint extraCount;
#define SOURCE_ORDER(i) scratch.rows[i].x

int compareWords(uvec4 a, uvec4 b) {
    for (int i = 0; i < 4; ++i)
        if (a[i] != b[i]) return a[i] < b[i] ? -1 : 1;
    return 0;
}

// Resolve ties using all captured values. Link offsets, patch addresses,
// allocation order and the number of cells do not participate.
int compareSource(uint a, uint b) {
    uvec4 ha = PRIM_TRAVERSAL(a), hb = PRIM_TRAVERSAL(b);
    uint ca = ha.y & SOURCE_CELL, cb = hb.y & SOURCE_CELL;
    if (ca != cb) return ca < cb ? -1 : 1;
    uvec4 ga = PRIM_GEO(a), gb = PRIM_GEO(b);
    uvec4 ma = PRIM_MATERIAL(a), mb = PRIM_MATERIAL(b);
    int c = compareWords(uvec4(ga.xyz,ha.x), uvec4(gb.xyz,hb.x));
    if (c != 0) return c;
    c = compareWords(uvec4(ma.w,ha.z,0u,0u),uvec4(mb.w,hb.z,0u,0u));
    if (c != 0) return c;
    if (!sharedGeometry(ha.x)) return compareWords(uvec4(ga.w,ma.xyz),uvec4(gb.w,mb.xyz));
    for (uint k = 1u; k < 4u; ++k) {
        c = compareWords(WIDE_DATA(ga.w,k), WIDE_DATA(gb.w,k));
        if (c != 0) return c;
    }
#ifdef ENTITY_REFLECTIONS_ENABLED
    if (domain == SOURCE_ORDERED_ENTITIES) {
        a -= terrainPrimitiveCapacity();
        b -= terrainPrimitiveCapacity();
        uint x = ENTITY_META(a,0u), y = ENTITY_META(b,0u);
        if (x != y) return x < y ? -1 : 1;
        for (uint k = 3u; k < 8u; ++k) {
            x = ENTITY_META(a,k); y = ENTITY_META(b,k);
            if (x != y) return x < y ? -1 : 1;
            if (k == 3u && x == 0u) break;
        }
        uint p = ENTITY_META(a,2u), q = ENTITY_META(b,2u);
        uint n = sourceTexels(a);
        for (uint k = 0u; k < n; ++k) {
            x = ENTITY_CAPTURE(p+k); y = ENTITY_CAPTURE(q+k);
            if (x != y) return x < y ? -1 : 1;
        }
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
    uint n = sourceLinks(PRIM_GEO(id), h.x);
#ifdef ENTITY_REFLECTIONS_ENABLED
    if (domain == SOURCE_ORDERED_ENTITIES) return uvec3(n,sourceTexels(id - terrainPrimitiveCapacity()),0u);
#endif
    uint ext = uint(sharedGeometry(h.x));
    if ((h.y & SOURCE_PAIR) != 0u) {
        uint bits = PRIM_TRAVERSAL(id+1u).x;
        n += sourceLinks(PRIM_GEO(id+1u), bits);
        ext += uint(sharedGeometry(bits));
    }
    return uvec3(n,0u,ext);
}

void decideSource(uint id, bool keep, uvec3 used) {
    if (!keep) {
        ++primPool.refused;
        return;
    }
    scratch.rows[id].y = extraCount;
    if (domain == SOURCE_ORDERED_FACES) return;
    uvec4 h = PRIM_TRAVERSAL(id);
    extraCount += sourceLinks(PRIM_GEO(id),h.x) - 1u;
    if ((h.y & SOURCE_PAIR) != 0u) {
        ++id;
        scratch.rows[id].y = extraCount;
        extraCount += sourceLinks(PRIM_GEO(id), PRIM_TRAVERSAL(id).x) - 1u;
    }
#ifdef ENTITY_REFLECTIONS_ENABLED
    if (domain == SOURCE_ORDERED_ENTITIES)
        ENTITY_META(id - terrainPrimitiveCapacity(),1u) = used.y;
#endif
}
#include "/fx/lib/SceneAdmission.glsl"

uvec3 orderDomain(uint group, uint base, uint n, uvec3 capacity) {
    domain = group;
    extraCount = 0u;
    primPool.ordered |= group;
    uint size = 0u;
    for (uint i = 0u; i < n; ++i) {
        uint id = base + i;
        scratch.rows[id].y = SOURCE_INVALID;
        if (group != SOURCE_ORDERED_FACES && (PRIM_TRAVERSAL(id).y & SOURCE_SECOND) != 0u) continue;
        SOURCE_ORDER(size) = id;
        ++size;
    }
    return admitSources(size, capacity);
}

// Reuse slots of rejected records first. Rejected invocations read only
// the decision map, so a publisher never overwrites another live source.
void placeLinks(uint base, uint n, uint extras) {
    uint found = 0u;
    for (uint i = 0u; found < extras; ++i) {
        if (i < n && scratch.rows[base+i].y != SOURCE_INVALID) continue;
        scratch.rows[base+found].x = base+i;
        ++found;
    }
}

void main() {
    uint t = terrainSources(), f = faceSources(), e = entitySources();
    uint tExtra = 0u, eExtra = 0u;
    uvec4 admitted = uvec4(t + primPool.terrainExtra,0u,0u,primPool.wideSources);
    if (admitted.x > budgetTerrain() || admitted.w > budgetWide()
        || (primPool.captureLoss & (SOURCE_STAGING_TERRAIN | SOURCE_STAGING_WIDE)) != 0u) {
        admitted.xw = orderDomain(SOURCE_ORDERED_TERRAIN,0u,t,uvec3(budgetTerrain(),0u,budgetWide())).xz;
        tExtra = extraCount;
    }
#ifdef ENTITY_REFLECTIONS_ENABLED
    admitted.yz = uvec2(e + primPool.entityExtra, primPool.reservedTexels);
    if (admitted.y > budgetEntities() || admitted.z > budgetTexels()
        || (primPool.captureLoss & (SOURCE_STAGING_ENTITIES | SOURCE_STAGING_PATCH)) != 0u) {
        admitted.yz = orderDomain(SOURCE_ORDERED_ENTITIES,terrainPrimitiveCapacity(),e,
                                 uvec3(budgetEntities(),budgetTexels(),0u)).xy;
        eExtra = extraCount;
    }
    entityPool.texelCount = admitted.z;
#endif
    primPool.publishedFaces = f;
    if (f > budgetFaces())
        primPool.publishedFaces = orderDomain(SOURCE_ORDERED_FACES,PRIM_END,f,uvec3(budgetFaces(),0u,0u)).x;
    placeLinks(0u,t,tExtra);
    placeLinks(terrainPrimitiveCapacity(),e,eExtra);
    primPool.admitted = admitted;
}
