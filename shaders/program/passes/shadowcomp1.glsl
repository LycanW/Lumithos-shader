// The ordinary path only settles the counts. The entire workgroup
// participates in source partitioning if a resource is oversubscribed.
#define SELECT_SCENE_SOURCES
#include "/program/IrisBindings.glsl"
layout(local_size_x = 128) in;
const ivec3 workGroups = ivec3(1, 1, 1);
#include "/lib/scene/SourceSelection.glsl"
#include "/lib/scene/SourcePartition.glsl"

void main() {
    uint t = terrainSources(), f = faceSources(), e = entitySources();
    uvec4 admitted = uvec4(t + primPool.terrainExtra, 0u, 0u, primPool.wideSources);
    // Only staged sources participate in selection. Wide reservations
    // rejected at capture have neither a primary slot nor spatial links.
    if ((primPool.captureLoss & SOURCE_STAGING_WIDE) != 0u) {
        admitted.w = primPool.admitted.w;
        syncSources(); // Finish reading the capture boundary before publishing.
    }
    if (admitted.x > budgetTerrain() || admitted.w > budgetWide()
        || (primPool.captureLoss & SOURCE_STAGING_TERRAIN) != 0u)
        admitted.xw = orderDomain(SOURCE_ORDERED_TERRAIN,0u,t,uvec3(budgetTerrain(),0u,budgetWide())).xz;
#ifdef ENTITY_REFLECTIONS_ENABLED
    if (gl_LocalInvocationIndex == 0u) resolvePairedTorches();
    admitted.yz = uvec2(e + primPool.entityExtra, primPool.reservedTexels);
    if (admitted.y > budgetEntities() || admitted.z > budgetTexels()
        || (primPool.captureLoss & (SOURCE_STAGING_ENTITIES | SOURCE_STAGING_PATCH)) != 0u)
        admitted.yz = orderDomain(SOURCE_ORDERED_ENTITIES,terrainPrimitiveCapacity(),e,
                                  uvec3(budgetEntities(),budgetTexels(),0u)).xy;
    if (gl_LocalInvocationIndex == 0u) entityPool.texelCount = admitted.z;
#endif
    if (f > budgetFaces())
        f = orderDomain(SOURCE_ORDERED_FACES,PRIM_END,f,uvec3(budgetFaces(),0u,0u)).x;
    if (gl_LocalInvocationIndex == 0u) {
        primPool.publishedFaces = f;
        primPool.admitted = admitted;
    }
}
