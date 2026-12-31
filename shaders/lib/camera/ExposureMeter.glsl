#ifndef LUMI_EXPOSURE_METER_GLSL
#define LUMI_EXPOSURE_METER_GLSL

#include "/lib/camera/Camera.glsl"

#if CAMERA_METERING_MODE == 3
const int CAMERA_METER_ZONES_PER_AXIS = 4;
const int CAMERA_METER_ZONE_SAMPLES_PER_AXIS = 8;
const uint CAMERA_METER_ZONES = uint(CAMERA_METER_ZONES_PER_AXIS * CAMERA_METER_ZONES_PER_AXIS);
const uint CAMERA_METER_FRAME_HISTOGRAM = CAMERA_METER_ZONES * CAMERA_METER_BINS;
const uint CAMERA_METER_HISTOGRAM_SIZE = CAMERA_METER_FRAME_HISTOGRAM + CAMERA_METER_BINS;
shared vec2 meterZoneReadings[CAMERA_METER_ZONES];
#else
const uint CAMERA_METER_HISTOGRAM_SIZE = CAMERA_METER_BINS;
#endif
shared uint meterHistogram[CAMERA_METER_HISTOGRAM_SIZE];

void accumulateMeterSample(uint firstBin, vec3 hdr, uint weight) {
    uvec2 sampleMeter = cameraMeterSample(hdr, weight);
    if (sampleMeter.y > 0u) atomicAdd(meterHistogram[firstBin + sampleMeter.x], sampleMeter.y);
}

// Return the trimmed mean in log luminance and the total valid sample weight.
vec2 meterHistogramReading(uint firstBin, vec2 percentileRange) {
    uint totalWeight = 0u;
    for (uint bin = 0u; bin < CAMERA_METER_BINS; ++bin) totalWeight += meterHistogram[firstBin + bin];
    if (totalWeight == 0u) return vec2(log2(CAMERA_METER_KEY), 0.0);

    vec2 bounds = float(totalWeight) * percentileRange;
    uint prefix = 0u;
    float sum = 0.0;
    for (uint bin = 0u; bin < CAMERA_METER_BINS; ++bin) {
        uint end = prefix + meterHistogram[firstBin + bin];
        float weight = max(min(float(end), bounds.y) - max(float(prefix), bounds.x), 0.0);
        float logLuminance = CAMERA_METER_MIN_LOG + (float(bin) + 0.5) * CAMERA_METER_BIN_WIDTH;
        sum += weight * logLuminance;
        prefix = end;
    }
    return vec2(sum / (bounds.y - bounds.x), float(totalWeight));
}

#if CAMERA_METERING_MODE == 3
float meterMultiZoneLogLuminance() {
    vec2 weightedSum = vec2(0.0);
    for (uint zone = 0u; zone < CAMERA_METER_ZONES; ++zone) {
        vec2 reading = meterZoneReadings[zone];
        weightedSum += vec2(reading.x, 1.0) * reading.y;
    }
    if (weightedSum.y == 0.0) return log2(CAMERA_METER_KEY);
    float sceneLogLuminance = weightedSum.x / weightedSum.y;

    // Hold broad highlights near linear 4.0 before exposure compensation.
    // Averaging a percentile band reacts smoothly to area and ignores the top 2%.
    const float highlightCeilingEV = 2.0;
    float highlightLogLuminance = meterHistogramReading(CAMERA_METER_FRAME_HISTOGRAM, vec2(0.90, 0.98)).x;
    return max(sceneLogLuminance, highlightLogLuminance + log2(CAMERA_METER_KEY) - highlightCeilingEV);
}
#endif

#endif
