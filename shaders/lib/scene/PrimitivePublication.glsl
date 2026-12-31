#ifndef LUMI_PRIMITIVE_PUBLICATION_GLSL
#define LUMI_PRIMITIVE_PUBLICATION_GLSL

#include "/lib/scene/SourceBudget.glsl"
#include "/lib/scene/ScenePublication.glsl"
#include "/lib/history/ReflectionPose.glsl"

#ifdef VOXEL_EMITTER_LIST
void registerSourceEmission(uint slot, ScenePrim pr) {
    vec2 a, b, c;
    unpackScenePrimUVs(pr.material,a,b,c);
    if (scenePrimEmissionLevel(pr.material.w) != 0u || triAtlasMacroMayEmit(a,b,c,sceneAtlasSize())
        || (isSceneQuad(pr.traversal.x) && triAtlasMacroMayEmit(a,c,a+c-b,sceneAtlasSize())))
        registerEmissiveVoxel(slot);
}
#endif

#ifdef ENTITY_REFLECTIONS_ENABLED
void publishEntity(uint src, uint pose) {
    publishEntityPatch(src);
    #ifdef ENTITY_REFLECTION_HISTORY
        publishReflectionPose(pose, frameCounter);
    #endif
}
#endif

void linkSource(uint id, ScenePrim pr, ivec3 cell, bool entity, uint src) {
    uint slot = voxelLinearIndex(cell);
#ifdef ENTITY_REFLECTIONS_ENABLED
    if (entity) {
        uint prev = atomicExchange(ENTITY_HEAD(slot),id);
        pr.traversal.y = prev;
        pr.traversal.w = src;
        if (prev == PRIM_END) {
            ENTITY_OCCUPIED_SLOT(id - terrainPrimitiveCapacity()) = slot;
            uint brick = voxelBrickIndex(cell >> 2);
            atomicOr(ENTITY_BRICK_BITS(voxelOccupancyWord(brick)),voxelOccupancyMask(brick));
        }
    } else
#endif
    {
        imageStore(voxelGridImg,cell,uvec4(CELL_TERRAIN));
        if (!scenePrimWater(pr.material.w)) writeSceneTint(slot,pr.traversal.z);
        uint prev = atomicExchange(surfacePool.surfaces[slot].primHead,id);
        pr.traversal.yzw = uvec3(prev,prev,0u);
    }
    writeScenePrimitive(id,pr);
}

void publishSource(uint id, bool entity, uint base, uint n, bool ordered) {
    if (ordered && scratch.rows[id].y == SOURCE_INVALID) return;
    ScenePrim pr = readScenePrimitive(id);
    uint slot = pr.traversal.y & SOURCE_CELL;
    uint ordinal = ordered ? scratch.rows[id].y : pr.traversal.w;
#ifdef ENTITY_REFLECTIONS_ENABLED
    if (entity) publishEntity(id - base, pr.traversal.z);
#endif
#ifdef VOXEL_EMITTER_LIST
    // Register the source once, before publishing its spatial aliases.
    if (!entity && !scenePrimWater(pr.material.w)) registerSourceEmission(slot, pr);
#endif
    ivec3 primary = sceneCell(slot);
    if (!sharedGeometry(pr.traversal.x)) {
        linkSource(id,pr,primary,entity,id-base);
        return;
    }
    uvec4 data = WIDE_DATA(pr.geo.w,0u);
    vec3 a = uintBitsToFloat(data.xyz);
    vec3 p0, e1, e2;
    unpackScenePrimGeo(pr.geo,pr.traversal.x,p0,e1,e2);
    SourceBox b = sourceBox(a,e1,e2);
    uint bits = pr.traversal.x;
    pr.traversal.x = bits | sourceBoundaries(primary,b);
    linkSource(id,pr,primary,entity,id-base);
    if (data.w == 1u) return;
    uint remaining = data.w-1u;
    for (int y = b.lo.y; y <= b.hi.y; ++y)
    for (int z = b.lo.z; z <= b.hi.z; ++z)
    for (int x = b.lo.x; x <= b.hi.x; ++x) {
        ivec3 cell = ivec3(x,y,z);
        if (voxelLinearIndex(cell) == slot || !sourceOverlapsCell(cell,a,e1,e2)) continue;
        uint link = ordered ? scratch.rows[base+ordinal].x : base+n+ordinal;
        pr.geo.xyz = floatBitsToUint(a - vec3(cell));
        pr.traversal.x = bits | sourceBoundaries(cell,b);
        linkSource(link,pr,cell,entity,id-base);
        ++ordinal;
        if (--remaining == 0u) return;
    }
}

#endif
