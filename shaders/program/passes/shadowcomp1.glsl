// One invocation settles the count header and any paired torch patches.
// Sorting and hole reuse are confined to an overfull resource domain.
#define SELECT_SCENE_SOURCES
#include "/program/IrisBindings.glsl"
#include "/lib/scene/SourceSelection.glsl"

layout(local_size_x = 1) in;
const ivec3 workGroups = ivec3(1, 1, 1);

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
    resolvePairedTorches();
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
