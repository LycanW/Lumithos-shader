#ifndef LIB_DISTANT_SURFACE_GLSL
#define LIB_DISTANT_SURFACE_GLSL

vec3 distantSurfaceColor(vec3 lodColor) {
    #ifdef DISTANT_HORIZONS_TEXTURES
        if (dh_hasTexture()) {
            // Iris selects face or model UVs and discards clear model texels.
            // DH stores a color ratio around 0.5; tile alpha weights that ratio.
            vec4 tile = dh_sampleTexture();
            return mix(lodColor, clamp(lodColor * (2.0 * tile.rgb), 0.0, 1.0), tile.a);
        }
    #endif
    return lodColor;
}

#endif
