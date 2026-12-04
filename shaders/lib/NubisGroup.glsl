// All invocations in the group integrate one ray. Distances and optical depths
// are independent until front-to-back compositing.
const int nubisGroupSize = int(gl_WorkGroupSize.x * gl_WorkGroupSize.y);
const int lightStrata = 8;
shared vec2 viewSamples[nubisViewSteps];
shared vec2 scattering[lightStrata];
shared float partialSun[nubisGroupSize];
shared vec2 lightSites[lightStrata];
shared int litCount;
shared vec2 integral; // transmittance, weighted mean distance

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
            int j = 0;
            for (int k = 0; k < lightStrata; ++k) {
                float target = (float(k) + 0.5) * stratum;
                while (j + 1 < count && prefix < target) {
                    ++j;
                    prefix += viewSamples[j].y;
                }
                lightSites[k] = vec2(viewSamples[j].x, stratum);
            }
        }
        integral = vec2(trans, mean / max(total, 1e-20));
    }
    barrier();
    vec3 light = getShadowLightDir();
    float phase = nubisViewPhase(ray, light);
    const int teamSize = 8;
    for (int batch = 0; batch < litCount; batch += nubisGroupSize / teamSize) {
        int sampleId = batch + lane / teamSize;
        int tap = lane % teamSize;
        partialSun[lane] = sampleId < litCount
            ? nubisLightDepth(origin + ray * lightSites[sampleId].x, light, tap, teamSize) : 0.0;
        barrier();
        if (tap == 0 && sampleId < litCount) {
            float sum = partialSun[lane];
            for (int j = 1; j < teamSize; ++j) sum += partialSun[lane + j];
            scattering[sampleId] = lightSites[sampleId].y * nubisScattering(phase, sum);
        }
        barrier();
    }
    vec4 result = nubisClear;
    if (lane == 0 && 1.0 - integral.x > 1e-5) {
        vec2 lightSum = vec2(0.0);
        for (int k = 0; k < litCount; ++k) lightSum += scattering[k];
        result = nubisRadiance(origin, ray, integral.y, integral.x, lightSum);
    }
    barrier();
    return result;
}

vec4 nubisGroupTrace(vec3 ray, int cap, float jitter, out float mean) {
    vec3 origin = nubisCamera();
    vec2 first, second;
    nubisViewSpans(origin, ray, nubisTraceDistance, first, second);
    vec4 front = nubisGroupMarch(origin, ray, first, cap, jitter);
    mean = first.y > first.x && front.a < 1.0 ? integral.y : 0.0;
    if (second.y <= second.x || (first.y > first.x && integral.x <= nubisTraceMinT)) return front;
    vec4 back = nubisGroupMarch(origin, ray, second, cap, jitter);
    float w = front.a * (1.0 - back.a);
    mean = (mean * (1.0 - front.a) + integral.y * w) / max(1.0 - front.a * back.a, 1e-20);
    return vec4(front.rgb + front.a * back.rgb, front.a * back.a);
}
