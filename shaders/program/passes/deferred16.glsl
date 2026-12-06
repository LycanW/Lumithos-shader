// Disabled: volumetric fog now evaluates at full render resolution in composite.glsl after translucency.
layout(local_size_x = 1, local_size_y = 1) in;
const ivec3 workGroups = ivec3(1, 1, 1);

void main() {}
