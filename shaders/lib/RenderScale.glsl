#ifndef LIB_RENDER_SCALE_GLSL
#define LIB_RENDER_SCALE_GLSL

// Iris ConstDirectiveParser requires numeric literals inside workGroupsRender.
// Rounded up slightly (+0.0001) so compute dispatch always covers renderRes() completely.
#if defined(TAA_ENABLED) && RENDER_SCALE == 1
    #define WORKGROUPS_RENDER_FULL   const vec2 workGroupsRender = vec2(0.7693, 0.7693);
    #define WORKGROUPS_RENDER_HALF_X const vec2 workGroupsRender = vec2(0.3847, 0.7693);
    #define WORKGROUPS_RENDER_HALF   const vec2 workGroupsRender = vec2(0.3847, 0.3847);
#elif defined(TAA_ENABLED) && RENDER_SCALE == 2
    #define WORKGROUPS_RENDER_FULL   const vec2 workGroupsRender = vec2(0.6668, 0.6668);
    #define WORKGROUPS_RENDER_HALF_X const vec2 workGroupsRender = vec2(0.3334, 0.6668);
    #define WORKGROUPS_RENDER_HALF   const vec2 workGroupsRender = vec2(0.3334, 0.3334);
#elif defined(TAA_ENABLED) && RENDER_SCALE == 3
    #define WORKGROUPS_RENDER_FULL   const vec2 workGroupsRender = vec2(0.5883, 0.5883);
    #define WORKGROUPS_RENDER_HALF_X const vec2 workGroupsRender = vec2(0.2942, 0.5883);
    #define WORKGROUPS_RENDER_HALF   const vec2 workGroupsRender = vec2(0.2942, 0.2942);
#elif defined(TAA_ENABLED) && RENDER_SCALE == 4
    #define WORKGROUPS_RENDER_FULL   const vec2 workGroupsRender = vec2(0.5001, 0.5001);
    #define WORKGROUPS_RENDER_HALF_X const vec2 workGroupsRender = vec2(0.2501, 0.5001);
    #define WORKGROUPS_RENDER_HALF   const vec2 workGroupsRender = vec2(0.2501, 0.2501);
#else
    #define WORKGROUPS_RENDER_FULL   const vec2 workGroupsRender = vec2(1.0, 1.0);
    #define WORKGROUPS_RENDER_HALF_X const vec2 workGroupsRender = vec2(0.5, 1.0);
    #define WORKGROUPS_RENDER_HALF   const vec2 workGroupsRender = vec2(0.5, 0.5);
#endif

#endif
