#ifndef LIB_TERRAIN_TRIANGLE_GLSL
#define LIB_TERRAIN_TRIANGLE_GLSL

// The classifier uses voxel-grid coordinates from the same decoded terrain triangle.
bool classifyTerrainFace(vec3 p0, vec3 p1, vec3 p2, vec3 normal, bool water,
                         out ivec3 cell, out vec3 localSum) {
    vec3 centroidPos = (p0 + p1 + p2) * (1.0 / 3.0);
    cell = ivec3(floor(centroidPos - normal * 0.004));
    localSum = vec3(0.0);
    if (water || !inVoxelBounds(cell) || maxOf(abs(normal)) <= 0.999) return false;

    vec3 local0 = p0 - vec3(cell);
    vec3 local1 = p1 - vec3(cell);
    vec3 local2 = p2 - vec3(cell);
    vec3 axis = abs(normal);
    float boundary = dot(normal, vec3(1.0)) > 0.0 ? 1.0 : 0.0;
    float d0 = abs(dot(local0, axis) - boundary);
    float d1 = abs(dot(local1, axis) - boundary);
    float d2 = abs(dot(local2, axis) - boundary);
    vec3 boundsMin = min(local0, min(local1, local2));
    vec3 boundsMax = max(local0, max(local1, local2));
    vec3 span = boundsMax - boundsMin;

    localSum = local0 + local1 + local2;
    return max(d0, max(d1, d2)) < 0.005
        && all(lessThan(abs((span + axis) - vec3(1.0)), vec3(0.006)))
        && all(greaterThanEqual(boundsMin, vec3(-0.005)))
        && all(lessThanEqual(boundsMax, vec3(1.005)));
}

void triangleVoxelRange(vec3 rawMin, vec3 rawMax, vec3 normal, bool entity,
                        out ivec3 cellMin, out ivec3 cellMax) {
    vec3 triMin = entity ? rawMin - vec3(1e-4) : rawMin - normal * 0.002 + vec3(1e-4);
    vec3 triMax = entity ? rawMax + vec3(1e-4) : rawMax - normal * 0.002 - vec3(1e-4);
    triMax = max(triMax, triMin);
    ivec3 gridMax = ivec3(VOXEL_RES_XZ - 1, VOXEL_RES_Y - 1, VOXEL_RES_XZ - 1);
    cellMin = max(ivec3(floor(triMin)), ivec3(0));
    cellMax = min(ivec3(floor(triMax)), gridMax);
    if (!entity) cellMax = min(cellMax, cellMin + ivec3(1));
}

float triangleVoxelPlaneLimit(vec3 normal) {
    return dot(abs(normal), vec3(0.5)) + 0.01;
}

#endif
