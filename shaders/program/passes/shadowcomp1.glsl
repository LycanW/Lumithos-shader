#define STAGE_VOXEL_GRID_WRITE
#include "/lib/SourceBudget.glsl"
#include "/lib/ScenePublication.glsl"

layout(local_size_x = 128) in;
const ivec3 workGroups = ivec3(128, 1, 1);

#ifdef ENTITY_REFLECTIONS_ENABLED
void publishEntity(uint src, uint pose) {
    uint first = ENTITY_META(src,2u);
    uint offset = ENTITY_META(src,1u);
    uint count = sourceTexels(src);
    for (uint i = 0u; i < count; ++i)
        ENTITY_TEXEL(offset+i) = ENTITY_CAPTURE(first+i);
    uint hand = ENTITY_META(src,3u);
    if (hand != 0u) {
        for (uint i = 0u; i < 4u; ++i)
            atomicAdd(entityPool.heldLightMoments[hand-1u][i],int(ENTITY_META(src,i+4u)));
    }
    #ifdef ENTITY_REFLECTION_HISTORY
        atomicOr(ENTITY_POSE_BITS_AT(entityPoseWord(pose,frameCounter)),1u << (pose & 31u));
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
    // A crossing face has precisely one sampling owner. Spatial aliases
    // carry that owner's ID for reverse lookup and segment exclusion.
    if (!entity && !scenePrimWater(pr.material.w)) {
        vec2 a, b, c;
        unpackScenePrimUVs(pr.material,a,b,c);
        if (scenePrimEmissionLevel(pr.material.w) != 0u || triAtlasMacroMayEmit(a,b,c,sceneAtlasSize())
            || (isSceneQuad(pr.traversal.x) && triAtlasMacroMayEmit(a,c,a+c-b,sceneAtlasSize())))
            registerEmissiveVoxel(slot);
    }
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

void main() {
    uint stride = gl_NumWorkGroups.x * gl_WorkGroupSize.x;
    uint t = terrainSources(), e = entitySources(), f = faceSources();
    uint modes = primPool.ordered;
    for (uint i = gl_GlobalInvocationID.x; i < t; i += stride)
        publishSource(i,false,0u,t,(modes & SOURCE_ORDERED_TERRAIN) != 0u);
#ifdef ENTITY_REFLECTIONS_ENABLED
    uint base = terrainPrimitiveCapacity();
    for (uint i = gl_GlobalInvocationID.x; i < e; i += stride)
        publishSource(base+i,true,base,e,(modes & SOURCE_ORDERED_ENTITIES) != 0u);
#endif
    for (uint i = gl_GlobalInvocationID.x; i < f; i += stride) {
        if ((modes & SOURCE_ORDERED_FACES) != 0u && scratch.rows[PRIM_END+i].y == SOURCE_INVALID) continue;
        uvec4 meta = FACE_DATA(i,2u);
        publishFace(meta.x & SOURCE_CELL,(meta.x >> 22u) & 7u,mappedFaceDesc(i,meta.y),meta.z & 0x1fffffffu);
    }
}
