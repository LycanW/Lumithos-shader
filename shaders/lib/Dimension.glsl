#ifndef LIB_DIMENSION_GLSL
#define LIB_DIMENSION_GLSL

// Selected by the entry point, not a user option. Root entries retain the
// Overworld environment; explicit Iris mappings select the other two.
#if !defined(LUMITHOS_NETHER) && !defined(LUMITHOS_END)
    #define LUMITHOS_OVERWORLD
#endif

#endif
