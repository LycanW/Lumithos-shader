#ifndef LIB_ENTITY_RAY_INPUT_GLSL
#define LIB_ENTITY_RAY_INPUT_GLSL

// The four uints are VkAccelerationStructureBuildRangeInfoKHR.
layout(std430, binding = 11) buffer EntityRayInput {
    uint primitiveCount;
    uint primitiveOffset;
    uint firstVertex;
    uint transformOffset;
    float positions[];
} entityRayInput;

#endif
