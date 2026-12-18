#ifndef LIB_SURFACE_CACHE_KEY_GLSL
#define LIB_SURFACE_CACHE_KEY_GLSL

#include "/lib/Resources.glsl"

const vec3 scLodBoundary = vec3(14.0, 36.0, 80.0);
const vec3 scLodBoundarySq = scLodBoundary * scLodBoundary;

uint scSelectLod(vec3 worldPos) {
    float d2 = dot(worldPos, worldPos);
    if (d2 < scLodBoundarySq.x) return 0u;
    if (d2 < scLodBoundarySq.y) return 1u;
    if (d2 < scLodBoundarySq.z) return 2u;
    return 3u;
}

float scCellSize(uint lod) {
    return 0.5 * float(1u << lod);
}

uint scNormalToFace(vec3 n) {
    return voxelFaceIndex(n, true);
}

void scFaceBasis(uint faceIdx, out vec3 N, out vec3 T, out vec3 B) {
    if (faceIdx == 0u)      { N = vec3( 1.0,  0.0,  0.0); T = vec3( 0.0,  1.0,  0.0); B = vec3( 0.0,  0.0,  1.0); }
    else if (faceIdx == 1u) { N = vec3(-1.0,  0.0,  0.0); T = vec3( 0.0,  1.0,  0.0); B = vec3( 0.0,  0.0, -1.0); }
    else if (faceIdx == 2u) { N = vec3( 0.0,  1.0,  0.0); T = vec3( 1.0,  0.0,  0.0); B = vec3( 0.0,  0.0, -1.0); }
    else if (faceIdx == 3u) { N = vec3( 0.0, -1.0,  0.0); T = vec3( 1.0,  0.0,  0.0); B = vec3( 0.0,  0.0,  1.0); }
    else if (faceIdx == 4u) { N = vec3( 0.0,  0.0,  1.0); T = vec3( 1.0,  0.0,  0.0); B = vec3( 0.0,  1.0,  0.0); }
    else                    { N = vec3( 0.0,  0.0, -1.0); T = vec3(-1.0,  0.0,  0.0); B = vec3( 0.0,  1.0,  0.0); }
}

vec3 scShiftedPosition(vec3 worldPos, vec3 normal, float cellSize) {
    return worldPos + cameraPositionFract + normal * (0.04 * cellSize);
}

ivec3 scCellFromShifted(vec3 shifted, uint lod) {
    if (lod == 0u) {
        return ((cameraPositionInt & 255) << 1) + ivec3(floor(shifted * 2.0));
    }
    int shift = int(lod - 1u);
    return worldBlockFromShifted(shifted) >> shift;
}

ivec3 scWorldCell(vec3 worldPos, vec3 normal, uint lod) {
    return scCellFromShifted(scShiftedPosition(worldPos, normal, scCellSize(lod)), lod);
}

// Cell coordinates wrap every 512 cells per axis.
// bits [0..8] = cell.x, [9..17] = cell.y, [18..26] = cell.z, [27..29] = faceIdx+1 (1..6, never 0!), [30..31] = lod
uint scPackKey(ivec3 cell, uint faceIdx, uint lod) {
    uint kx = uint(cell.x) & 511u;
    uint ky = uint(cell.y) & 511u;
    uint kz = uint(cell.z) & 511u;
    return kx | (ky << 9u) | (kz << 18u) | ((faceIdx + 1u) << 27u) | ((lod & 3u) << 30u);
}

void scUnpackKey(uint key, out ivec3 modCell, out uint faceIdx, out uint lod) {
    modCell = ivec3(int(key & 511u), int((key >> 9u) & 511u), int((key >> 18u) & 511u));
    faceIdx = ((key >> 27u) & 7u) - 1u;
    lod     = (key >> 30u) & 3u;
}

vec3 scCellCenter(ivec3 cell, uint lod) {
    if (lod == 0u) {
        ivec3 cameraCell = (cameraPositionInt & 255) << 1;
        ivec3 relative = ((cell - cameraCell + 256) & 511) - 256;
        return (vec3(relative) + 0.5) * 0.5 - cameraPositionFract;
    }
    int shift = int(lod - 1u);
    ivec3 cameraCell = cameraPositionInt >> shift;
    ivec3 relative = ((cell - (cameraCell & 511) + 256) & 511) - 256;
    ivec3 origin = (cameraCell + relative) << shift;
    return vec3(origin - cameraPositionInt) - cameraPositionFract + 0.5 * scCellSize(lod);
}

#endif
