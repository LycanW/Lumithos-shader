#ifndef LUMI_RASTER_WEIGHTS_GLSL
#define LUMI_RASTER_WEIGHTS_GLSL

// x: sky and diffuse bounces; y: locally sampled emitters. Keep the emitter
// transition narrower so its remaining trace weight can carry both signals.
vec2 rasterDiffuseWeights(vec3 worldPos) {
    #ifndef DIFFUSE_PATH_TRACING
        return vec2(1.0);
    #else
        vec3 voxel = worldToVoxelPos(worldPos);
        vec3 edge = min(voxel, vec3(VOXEL_RES_XZ, VOXEL_RES_Y, VOXEL_RES_XZ) - voxel);
        return 1.0 - smoothstep(vec2(0.0), vec2(16.0, 10.0), vec2(minOf(edge)));
    #endif
}

#endif
