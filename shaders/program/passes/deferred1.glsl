// Direct local-light NEE is integrated into deferred.glsl for this branch so
// primary and bounce vertices share one Plan A light grid, Plan B guide cell
// and MIS state. This pass remains as an empty indirect-dispatch placeholder.
layout(local_size_x = 8, local_size_y = 8) in;

void main() {}
