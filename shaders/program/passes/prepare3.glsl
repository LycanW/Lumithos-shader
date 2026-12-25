// No-op placeholder: DrainGrid now runs in deferred13 after diffuse/specular
// lookups enqueue pending keys, matching Luminolith's frame order.
layout(local_size_x = 64) in;
const ivec3 workGroups = ivec3(1, 1, 1);
void main() {}
