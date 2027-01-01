#ifndef LUMI_SCENE_ADMISSION_GLSL
#define LUMI_SCENE_ADMISSION_GLSL

// Overflow only. One entry per complete source, including a paired terrain
// face. The comparator sees immutable world data, never cost or arrival ID.
// The heap and the decision map are different words of the temporary arena.
// Pass the replacement by value. There is no transient store at the root
// to alias the variable-indexed stores along the descent.
void siftSources(uint pos, uint count, uint src) {
    while (pos < (count >> 1u)) {
        uint child = 2u * pos + 1u;
        if (child + 1u < count && sourceBefore(SOURCE_ORDER(child + 1u), SOURCE_ORDER(child))) ++child;
        uint next = SOURCE_ORDER(child);
        if (!sourceBefore(next, src)) break;
        SOURCE_ORDER(pos) = next;
        pos = child;
    }
    SOURCE_ORDER(pos) = src;
}

uvec3 admitSources(uint count, uvec3 capacity) {
    for (uint i = count >> 1u; i > 0u; --i) siftSources(i - 1u, count, SOURCE_ORDER(i - 1u));
    uvec3 used = uvec3(0u);
    while (count != 0u) {
        if (used.x == capacity.x || (domain == SOURCE_ORDERED_ENTITIES && used.y == capacity.y)) {
            primPool.refused += count;
            break;
        }
        uint src = SOURCE_ORDER(0u);
        --count;
        uvec3 cost = sourceCost(src);
        bool keep = all(lessThanEqual(cost, capacity - used));
        decideSource(src, keep);
        if (keep) used += cost;
        // Finish every use of the current root before publishing its successor.
        if (count != 0u) siftSources(0u, count, SOURCE_ORDER(count));
    }
    return used;
}
#endif
