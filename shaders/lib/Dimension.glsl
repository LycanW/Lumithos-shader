#ifndef LIB_DIMENSION_GLSL
#define LIB_DIMENSION_GLSL

// Selected by the entry point, not a user option. Root entries retain the
// Overworld environment; explicit Iris mappings select the Nether.
#if !defined(LUMITHOS_NETHER)
    #define LUMITHOS_OVERWORLD
#endif

#endif
