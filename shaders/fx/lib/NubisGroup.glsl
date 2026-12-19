// All invocations in the group integrate one ray. Distances and optical depths
// are independent until front-to-back compositing.
const int nubisGroupSize = int(gl_WorkGroupSize.x * gl_WorkGroupSize.y);
const int lightStrata = 8;
shared vec2 viewSamples[nubisViewSteps];
#ifdef NUBIS_CONTINUOUS_TRANSPORT
shared vec3 scattering[lightStrata];
#else
shared vec2 scattering[lightStrata];
#endif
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
    #ifndef NUBIS_CONTINUOUS_TRANSPORT
    float phase = nubisViewPhase(ray, light);
    #endif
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
            #ifdef NUBIS_CONTINUOUS_TRANSPORT
            // Same Nubis scattering lobes, with the view phase deferred to resolve.
            scattering[sampleId] = lightSites[sampleId].y * vec3(exp(-sum), 0.09 * exp(-0.24 * sum),
                                                               mix(0.38, 1.05, exp(-0.32 * sum)));
            #else
            scattering[sampleId] = lightSites[sampleId].y * nubisScattering(phase, sum);
            #endif
        }
        barrier();
    }
    vec4 result = nubisClear;
    if (lane == 0 && 1.0 - integral.x > 1e-5) {
        #ifdef NUBIS_CONTINUOUS_TRANSPORT
        vec3 lightSum = vec3(0.0);
        #else
        vec2 lightSum = vec2(0.0);
        #endif
        for (int k = 0; k < litCount; ++k) lightSum += scattering[k];
        #ifdef NUBIS_CONTINUOUS_TRANSPORT
        result = vec4(lightSum, integral.x);
        #else
        result = nubisRadiance(origin, ray, integral.y, integral.x, lightSum);
        #endif
    }
    barrier();
    return result;
}

vec4 nubisGroupTrace(vec3 ray, int cap, float jitter, out float mean) {
    vec3 origin = nubisCamera();
    vec2 first, second;
    nubisViewSpans(origin, ray, nubisTraceDistance, first, second);
    int spans = second.y > second.x ? 2 : 1;
    vec4 front = nubisClear;
    mean = 0.0;
    // The whole workgroup marches the same span and reads the same shared
    // transmittance before deciding whether the far span contributes.
    for (int i = 0; i < spans; ++i) {
        vec4 layer = nubisGroupMarch(origin, ray, i == 0 ? first : second, cap, jitter);
        if (i == 0) {
            front = layer;
            mean = first.y > first.x && front.a < 1.0 ? integral.y : 0.0;
            if (first.y > first.x && integral.x <= nubisTraceMinT) break;
        } else {
            float w = front.a * (1.0 - layer.a);
            mean = (mean * (1.0 - front.a) + integral.y * w) / max(1.0 - front.a * layer.a, 1e-20);
            front = vec4(front.rgb + front.a * layer.rgb, front.a * layer.a);
        }
    }
    return front;
}
