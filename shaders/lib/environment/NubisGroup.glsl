// All invocations in the group integrate one ray. Distances and optical depths
// are independent until front-to-back compositing.
const int nubisGroupSize = int(gl_WorkGroupSize.x * gl_WorkGroupSize.y);
const int lightStrata = 8;
shared vec2 viewSamples[nubisViewSteps];
shared vec3 scattering[lightStrata];
shared vec2 partialDepth[nubisGroupSize];
shared vec2 lightSites[lightStrata];
shared int litCount;
shared float totalT;
shared vec2 layerDistances; // Centroid of each half of the visible opacity.

vec4 nubisGroupMarch(vec3 origin, vec3 ray, vec2 span, int cap, float jitter) {
    if (span.y <= span.x) return nubisClear;
    int lane = int(gl_LocalInvocationIndex);
    NubisMarchGrid grid = nubisMarchGrid(span, cap);
    for (int i = lane; i < grid.steps; i += nubisGroupSize) {
        viewSamples[i] = nubisViewSample(origin, ray, span, grid, i, jitter);
    }
    barrier();
    if (lane == 0) {
        float trans = 1.0, mean = 0.0, total = 0.0;
        int count = 0;
        for (int i = 0; i < grid.steps; ++i) {
            vec2 sampleData = viewSamples[i];
            if (sampleData.y >= 1.0) continue;
            if (trans > nubisScatterMinT) {
                float w = trans * (1.0 - sampleData.y);
                viewSamples[count++] = vec2(sampleData.x, w);
                mean += sampleData.x * w;
                total += w;
            }
            trans *= sampleData.y;
            if (trans < nubisTraceMinT) break;
        }
        litCount = min(count, lightStrata);
        if (count <= lightStrata) {
            for (int j = 0; j < count; ++j) lightSites[j] = viewSamples[j];
        } else {
            // Integrate incident light in equal intervals of visible opacity.
            float stratum = total / float(lightStrata);
            float prefix = viewSamples[0].y;
            int j = 0, previous = -1;
            litCount = 0;
            for (int k = 0; k < lightStrata; ++k) {
                float target = (float(k) + 0.5) * stratum;
                while (j + 1 < count && prefix < target) {
                    ++j;
                    prefix += viewSamples[j].y;
                }
                // Adjacent strata can select exactly the same density sample.
                // Trace the two light paths once, preserving their full weight.
                if (j == previous) {
                    lightSites[litCount - 1].y += stratum;
                } else {
                    lightSites[litCount++] = vec2(viewSamples[j].x, stratum);
                    previous = j;
                }
            }
        }
        totalT = trans;
        float halfWeight = 0.5 * total;
        float remaining = halfWeight, front = 0.0;
        for (int j = 0; j < count && remaining > 0.0; ++j) {
            float w = min(viewSamples[j].y, remaining);
            front += viewSamples[j].x * w;
            remaining -= w;
        }
        layerDistances = vec2(front, mean - front) / max(halfWeight, 1e-20);
    }
    barrier();
    vec3 sunDir = getSunDir();
    const int teamSize = 8;
    for (int batch = 0; batch < litCount; batch += nubisGroupSize / teamSize) {
        int sampleId = batch + lane / teamSize;
        int tap = lane % teamSize;
        CloudSky sky;
        if (sampleId < litCount) {
            vec3 p = origin + ray * lightSites[sampleId].x;
            sky = cloudSkyAt(p, sunDir);
            partialDepth[lane] = nubisShadowPair(p, sky, tap, teamSize);
        }
        barrier();
        if (tap == 0 && sampleId < litCount) {
            vec2 sum = partialDepth[lane];
            for (int j = 1; j < teamSize; ++j) sum += partialDepth[lane + j];
            scattering[sampleId] = lightSites[sampleId].y * nubisTransport(ray, sky, sum);
        }
        barrier();
    }
    vec4 result = nubisClear;
    if (lane == 0 && 1.0 - totalT > 1e-5) {
        vec3 lightSum = vec3(0.0);
        for (int k = 0; k < litCount; ++k) lightSum += scattering[k];
        #ifdef NUBIS_CONTINUOUS_TRANSPORT
        result = vec4(lightSum, totalT);
        #else
        result = nubisRadiance(origin, ray, layerDistances, totalT, lightSum, diffuseAtmosphere(ray));
        #endif
    }
    barrier();
    return result;
}

vec4 nubisGroupTrace(vec3 ray, int cap, float jitter, out vec2 distances) {
    vec3 origin = nubisCamera();
    vec2 first, second;
    nubisViewSpans(origin, ray, nubisTraceDistance, first, second);
    int spans = second.y > second.x ? 2 : 1;
    vec4 front = nubisClear;
    distances = vec2(0.0);
    // The whole workgroup marches the same span and reads the same shared
    // transmittance before deciding whether the far span contributes.
    for (int i = 0; i < spans; ++i) {
        vec4 layer = nubisGroupMarch(origin, ray, i == 0 ? first : second, cap, jitter);
        if (i == 0) {
            front = layer;
            if (first.y > first.x && front.a < 1.0) distances = layerDistances;
            if (first.y > first.x && totalT <= nubisTraceMinT) break;
        } else {
            float w = front.a * (1.0 - layer.a);
            distances = (distances * (1.0 - front.a) + layerDistances * w) / max(1.0 - front.a * layer.a, 1e-20);
            front = vec4(front.rgb + front.a * layer.rgb, front.a * layer.a);
        }
    }
    return front;
}
