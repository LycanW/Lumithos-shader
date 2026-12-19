// Read-only passes opt in before loading host resources.
#ifdef LUMI_READONLY_REFLECTION_GEOMETRY
    #define REFLECTION_GEOMETRY_ACCESS readonly restrict
#else
    #define REFLECTION_GEOMETRY_ACCESS coherent
#endif
