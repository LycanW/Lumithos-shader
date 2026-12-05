#ifndef LIB_BLOCK_PARALLAX_GLSL
#define LIB_BLOCK_PARALLAX_GLSL

vec2 traceBlockParallax(sampler2D heightMap, vec2 uv, vec2 uvDx, vec2 uvDy,
                        vec3 viewPos, vec3 posDx, vec3 posDy, vec4 quadBounds,
                        out vec3 wallNormalView) {
    wallNormalView = vec3(0.0);
    ivec2 atlasSize = textureSize(heightMap, 0);
    vec2 atlasPixels = vec2(atlasSize);
    // Fade as each screen pixel covers more height-map texels.
    float texelsPerPixel = max(length(uvDx * atlasPixels), length(uvDy * atlasPixels));
    float screenFade = 1.0 - smoothstep(0.75, 2.0, texelsPerPixel);
    if (screenFade <= 0.0) return uv;

    ivec2 tileMin = max(ivec2(floor(quadBounds.xy * atlasPixels + 1e-3)), ivec2(0));
    ivec2 tileMax = min(ivec2(ceil(quadBounds.zw * atlasPixels - 1e-3)), atlasSize);
    ivec2 tileSize = tileMax - tileMin;
    if (any(lessThan(tileSize, ivec2(2)))) return uv;

    vec2 atlasPos = uv * atlasPixels;
    ivec2 startTexel = clamp(ivec2(floor(atlasPos)), tileMin, tileMax - 1);
    ivec2 cell = startTexel - tileMin;
    vec2 subTexel = clamp(atlasPos - vec2(startTexel), 0.0, 1.0);
    float surfaceDepth = 1.0 - texelFetch(heightMap, startTexel, 0).a;
    if (surfaceDepth <= 0.5 / 255.0) return uv;

    // Project the eye direction into the quad's UV basis. The derivatives account
    // for partial block faces, rotated UVs and non-square texture regions.
    vec3 planeNormal = cross(posDx, posDy);
    float planeArea2 = dot(planeNormal, planeNormal);
    if (planeArea2 <= 1e-22) return uv;
    vec3 viewDir = normalize(-viewPos);
    float cosine = abs(dot(planeNormal, viewDir)) * inversesqrt(planeArea2);
    vec3 basisX = cross(posDy, planeNormal) / planeArea2;
    vec3 basisY = cross(planeNormal, posDx) / planeArea2;
    vec2 uvBasis = vec2(dot(basisX, viewDir), dot(basisY, viewDir));
    // Per-pixel angle fading makes a nearby flat floor appear shallower at the
    // sides of the screen. Limit grazing rays by footprint and travel instead.
    vec2 rayStep = -(uvDx * uvBasis.x + uvDy * uvBasis.y) * atlasPixels *
        (BLOCK_PARALLAX_DEPTH * screenFade / max(cosine, 1e-3));

    // Bound the number of crossed texels even on high-resolution material packs.
    const int MAX_CELLS = 80;
    float travel = abs(rayStep.x) + abs(rayStep.y);
    float travelScale = min(1.0, (float(MAX_CELLS) - 2.0) / max(travel, 1e-8));
    rayStep *= travelScale;

    ivec2 direction = ivec2(sign(rayStep));
    vec2 depthPerTexel = 1.0 / max(abs(rayStep), vec2(1e-8));
    vec2 nextDepth = mix(subTexel, 1.0 - subTexel, greaterThan(rayStep, vec2(0.0))) * depthPerTexel;
    nextDepth = mix(nextDepth, vec2(2.0), equal(direction, ivec2(0)));
    float enteredAt = 0.0;
    ivec2 enteredThrough = ivec2(0);
    ivec2 crossedTexels = ivec2(0);

    // Intersect the flat height of each texel and its vertical walls in ray order.
    for (int i = 0; i < MAX_CELLS; ++i) {
        float exitDepth = min(nextDepth.x, nextDepth.y);
        if (surfaceDepth <= exitDepth) {
            ivec2 hitTexel = tileMin + cell;
            bool wallHit = surfaceDepth < enteredAt;
            // A wall is hit at the cell entry, not at the texel center. Preserve
            // the position along its edge so adjacent pixels do not jump in UV.
            float hitDepth = wallHit ? enteredAt : surfaceDepth;
            vec2 hitSubTexel = clamp(subTexel + rayStep * hitDepth - vec2(crossedTexels), 0.001, 0.999);
            if (wallHit) {
                vec2 wall = -vec2(enteredThrough);
                wallNormalView = normalize(basisX * dot(wall, uvDx) + basisY * dot(wall, uvDy))
                    * (screenFade * travelScale);
            }
            return clamp(vec2(hitTexel) + hitSubTexel, vec2(tileMin) + 0.5, vec2(tileMax) - 0.5) / atlasPixels;
        }

        bvec2 crossEdge = lessThanEqual(nextDepth, vec2(exitDepth));
        enteredThrough = ivec2(crossEdge) * direction;
        enteredAt = exitDepth;
        nextDepth += vec2(crossEdge) * depthPerTexel;
        crossedTexels += enteredThrough;
        // Minecraft terrain textures repeat. Wrap within this tile, never into the next atlas sprite.
        cell += enteredThrough;
        cell += tileSize * ivec2(lessThan(cell, ivec2(0)));
        cell -= tileSize * ivec2(greaterThanEqual(cell, tileSize));
        surfaceDepth = 1.0 - texelFetch(heightMap, tileMin + cell, 0).a;
    }
    return uv;
}

#endif
