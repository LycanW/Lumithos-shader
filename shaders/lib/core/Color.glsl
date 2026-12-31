#ifndef LUMI_COLOR_GLSL
#define LUMI_COLOR_GLSL

// Rec. 709 channel weights, shared by metering and material filters.
float luma(vec3 c) { return dot(c, vec3(0.2126, 0.7152, 0.0722)); }
vec3 srgbToLinear(vec3 c) { return pow(max(c, vec3(0.0)), vec3(2.2)); }
vec3 linearToSrgb(vec3 c) { return pow(max(c, vec3(0.0)), vec3(1.0 / 2.2)); }

// ---- YCoCg Color Transform ----
vec3 rgbToYCoCg(vec3 rgb) {
    float y  = dot(rgb, vec3(0.25, 0.5, 0.25));
    float co = 0.5 * (rgb.r - rgb.b);
    float cg = 0.5 * rgb.g - 0.25 * (rgb.r + rgb.b);
    return vec3(y, co, cg);
}

vec3 yCoCgToRgb(vec3 ycc) {
    float tmp = ycc.x - ycc.z;
    return max(vec3(tmp + ycc.y, ycc.x + ycc.z, tmp - ycc.y), vec3(0.0));
}

#endif
