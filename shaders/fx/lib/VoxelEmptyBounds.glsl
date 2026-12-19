// Bits 0..2 are scene flags. Empty cells pack inclusive xyz min/max
// in bits 3..14. Bit 15 selects brick units instead of voxel units.
// With max.xyz == 0 the only valid local box is the origin. Use the
// otherwise unused min bits as log2(span). Occupied cells use flags only.
const uint EMPTY_CUBE_16 = 0xfe00u;
const uint EMPTY_CUBE_32 = 5u << 3u;
const uint EMPTY_CUBE_64 = 6u << 3u;

// A zero box at the origin is equivalent to a single voxel step.
ivec3 voxelNodeExit(ivec3 cell, ivec3 stepPos, uint descriptor) {
    if (descriptor < 512u) {
        int shift = int(descriptor >> 3u);
        ivec3 limit = ivec3(VOXEL_RES_XZ, VOXEL_RES_Y, VOXEL_RES_XZ);
        return min(((cell >> shift) + stepPos) << shift, limit);
    }
    ivec3 endpoint = ivec3((uvec3(descriptor) >> uvec3(ivec3(3, 5, 7) + stepPos * 6)) & 3u);
    int scale = int(descriptor >> 15u) * 2;
    return (cell & ~((4 << scale) - 1)) + ((endpoint + stepPos) << scale);
}

ivec3 voxelInsideNode(ivec3 cell, ivec3 stepPos, ivec3 nodeExit, vec3 pos) {
    ivec3 inside = nodeExit - stepPos;
    return clamp(ivec3(floor(pos)), min(cell, inside), max(cell, inside));
}

// Choose one crossed axis even at an edge or corner. All traversal schedules
// use the same tie order, face convention and conservative AADF step.
void advanceVoxelRay(vec3 vOrigin, vec3 traceDir, vec3 invDir, ivec3 stepPos, uint cell,
                     inout ivec3 vCoord, inout float tCur, out int entryFace) {
    ivec3 nodeExit = voxelNodeExit(vCoord, stepPos, cell);
    vec3 tPlane = (vec3(nodeExit) - vOrigin) * invDir;

    bool crossX = tPlane.x <= tPlane.y && tPlane.x <= tPlane.z;
    bool crossY = !crossX && tPlane.y <= tPlane.z;
    float tNext = crossX ? tPlane.x : (crossY ? tPlane.y : tPlane.z);
    entryFace = crossX ? stepPos.x : (crossY ? 2 + stepPos.y : 4 + stepPos.z);

    tCur = max(tCur, tNext);
    vec3 nextPos = vOrigin + traceDir * tCur;
    // Step outside only on the crossed axis. GLSL 4.30 lacks integer mix.
    vCoord = voxelInsideNode(vCoord, stepPos, nodeExit, nextPos);
    ivec3 outside = nodeExit + stepPos - 1;
    if (crossX) vCoord.x = outside.x;
    else if (crossY) vCoord.y = outside.y;
    else vCoord.z = outside.z;
}
