// Iris discovers a boolean pack option through #ifdef or #ifndef.
// Keep the solid-terrain varyings identical in both stages. Cutouts retain
// explicit material gradients without displacing the texture coordinates.
#ifdef BLOCK_PARALLAX
    #if defined(STAGE_TERRAIN) && defined(MC_NORMAL_MAP)
        #define TERRAIN_MATERIAL_GRADIENTS
        #ifdef TERRAIN_SOLID_PASS
            #define TERRAIN_PARALLAX
        #endif
    #endif
#endif
