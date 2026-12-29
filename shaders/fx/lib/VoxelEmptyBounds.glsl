// Empty cells have neither terrain nor entities. Store two inclusive xyz
// endpoints in bits 3..14, in units of 1, 4 (bit 15) or 16 (bit 1).
// The latter reuses the opaque flag, which is meaningful only with terrain.
const uint EMPTY_CUBE_16 = 0xfe00u;
const uint EMPTY_REGION_UNITS = 2u;

// All three scales use the same endpoint selection and aligned parent.
ivec3 voxelNodeExit(ivec3 cell, ivec3 stepPos, uint descriptor) {
    int scale = int((descriptor >> 15u) | (descriptor & EMPTY_REGION_UNITS)) * 2;
    ivec3 endpoint = ivec3((uvec3(descriptor) >> uvec3(ivec3(3, 5, 7) + stepPos * 6)) & 3u);
    return (cell & -(4 << scale)) + ((endpoint + stepPos) << scale);
}

ivec3 voxelInsideNode(ivec3 cell, ivec3 stepPos, ivec3 nodeExit, vec3 pos) {
    ivec3 inside = nodeExit - stepPos;
    return clamp(ivec3(floor(pos)), min(cell, inside), max(cell, inside));
}

// One axis even at a corner. Equal times prefer X, then Y, then Z.
ivec3 voxelCrossing(vec3 plane, ivec3 stepPos, inout float tCur, out int entryFace) {
    float tNext = minOf(plane);
    bool crossX = plane.x == tNext;
    bool crossY = !crossX && plane.y == tNext;
    entryFace = crossX ? stepPos.x : (crossY ? 2 + stepPos.y : 4 + stepPos.z);
    tCur = max(tCur, tNext);
    return ivec3(crossX, crossY, !(crossX || crossY));
}

// The voxel exit plane is already available from the geometry tests.
void advanceOccupiedVoxel(vec3 plane, ivec3 stepPos, inout ivec3 vCoord,
                          inout float tCur, out int entryFace) {
    ivec3 axis = voxelCrossing(plane, stepPos, tCur, entryFace);
    vCoord += axis * (stepPos * 2 - 1);
}

void advanceVoxelRay(vec3 vOrigin, vec3 traceDir, vec3 invDir, ivec3 stepPos, uint cell,
                     inout ivec3 vCoord, inout float tCur, out int entryFace) {
    ivec3 nodeExit = voxelNodeExit(vCoord, stepPos, cell);
    vec3 tPlane = (vec3(nodeExit) - vOrigin) * invDir;
    ivec3 axis = voxelCrossing(tPlane, stepPos, tCur, entryFace);
    vec3 nextPos = vOrigin + traceDir * tCur;
    ivec3 inside = voxelInsideNode(vCoord, stepPos, nodeExit, nextPos);
    ivec3 outside = nodeExit + stepPos - 1;
    vCoord = (inside & (axis - 1)) | (outside & -axis);
}
