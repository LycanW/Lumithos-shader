// Publish a contiguous range for each cell before any lighting queries.
// Exactly one workgroup. Every accepted candidate has one ticket, so all
// ranges together fit MAX_SCENE_LIGHTS regardless of spatial distribution.
#include "/lib/Resources.glsl"

layout(local_size_x = 128) in;
const ivec3 workGroups = ivec3(1, 1, 1);
shared uint bases[LIGHT_CELL_TOTAL];

void main() {
    uint lane = gl_LocalInvocationIndex;
    uint count = emitterCandidateCount();

    if (lane == 0u) {
        uint base = 0u;
        for (uint id = 0u; id < LIGHT_CELL_TOTAL; ++id) {
            bases[id] = base;
            lightList.cells[id].x = base;
            base += lightList.cells[id].y;
        }
    }
    barrier();

    for (uint i = lane; i < count; i += gl_WorkGroupSize.x) {
        uint ticket = lightList.pending[i];
        if (ticket == 0u) continue;
        uvec2 cellRank = decodeEmitterTicket(ticket);
        lightList.cellLights[bases[cellRank.x] + cellRank.y] = i;
    }
}
