#version 430 compatibility

// Official AMD FidelityFX FSR 3.1.4 Pass 2: ShadingChangePyramid + FarthestDepthMip1 (MIT).
// Reference: ffx_fsr3upscaler_shading_change_pyramid.h + ffx_fsr3upscaler_luma_pyramid.h
// Runs at render resolution (16x16 workgroups -> 1 pixel/thread, zero dynamic array indexing)
// and reduces in shared memory into Mip 0 (rRes/2) + FarthestDepthMip1, Mip 1 (rRes/4), Mip 2 (rRes/8).
#include "/lib/FSR3.glsl"
#include "/lib/RenderScale.glsl"

layout(local_size_x = 16, local_size_y = 16) in;
WORKGROUPS_RENDER_FULL

uniform sampler2D scratchTex;
uniform sampler2D lightGuideTex;
uniform sampler2D taaHistTex;
uniform sampler2D exposureTex;

layout(rgba16f) uniform writeonly image2D diffuseWorkImg;

shared vec3 sSrc[16][16];  // (diff, sgn, farthestDepthInMeters)
shared vec2 sMip0[8][8];
shared vec2 sMip1[4][4];

void sort5(inout float s0, inout float s1, inout float s2, inout float s3, inout float s4) {
    float t;
    t = min(s0, s3); s3 = max(s0, s3); s0 = t;
    t = min(s1, s4); s4 = max(s1, s4); s1 = t;
    t = min(s0, s2); s2 = max(s0, s2); s0 = t;
    t = min(s1, s3); s3 = max(s1, s3); s1 = t;
    t = min(s0, s1); s1 = max(s0, s1); s0 = t;
    t = min(s2, s4); s4 = max(s2, s4); s2 = t;
    t = min(s1, s2); s2 = max(s1, s2); s1 = t;
    t = min(s3, s4); s4 = max(s3, s4); s3 = t;
    t = min(s2, s3); s3 = max(s2, s3); s2 = t;
}

// Bit-exact official AMD FSR 3.1.4 ComputeMinimumDifference using pure scalar shift-registers
// (avoids dynamic array indexing so GPU shader compilers optimize in milliseconds).
float computeMinimumDifference(float a0, float a1, float a2, float a3, float a4,
                               float b0, float b1, float b2, float b3, float b4) {
    sort5(a0, a1, a2, a3, a4);
    sort5(b0, b1, b2, b3, b4);

    float fMinDiff = FSR3_FP16_MAX - 1.0;
    float fMax = min(a4, b4);

    if (fMax > FSR3_FP32_MIN) {
        for (int i = 0; i < 5; ++i) {
            float fDiff = a0 - b0;
            if (abs(fDiff) > FSR3_FP16_MIN) {
                fDiff = sign(fDiff) * (1.0 - fsr3MinDividedByMax(a0, b0));
                fMinDiff = (abs(fDiff) < abs(fMinDiff)) ? fDiff : fMinDiff;
                if (a0 < b0) {
                    a0 = a1; a1 = a2; a2 = a3; a3 = a4;
                } else {
                    b0 = b1; b1 = b2; b2 = b3; b3 = b4;
                }
            } else {
                fMinDiff = FSR3_FP16_MAX;
                break;
            }
        }
    }

    return fMinDiff * float(fMinDiff < (FSR3_FP16_MAX - 1.0));
}

float loadCurrLumaClamped(ivec2 base, ivec2 off, ivec2 maxR, float exposure) {
    ivec2 p = clamp(base + off, ivec2(0), maxR);
    return max(max(texelFetch(scratchTex, p, 0).a, 0.0) * exposure, FSR3_EPSILON);
}

float loadPrevLumaClamped(ivec2 base, ivec2 off, ivec2 maxR, ivec2 prevStateOff, float exposure) {
    ivec2 p = clamp(base + off, ivec2(0), maxR);
    return max(max(texelFetch(taaHistTex, p + prevStateOff, 0).r, 0.0) * exposure, FSR3_EPSILON);
}

void main() {
    ivec2 rp = ivec2(gl_GlobalInvocationID.xy);
    ivec2 lid = ivec2(gl_LocalInvocationID.xy);
    ivec2 rRes = renderRes();
    ivec2 dRes = displayRes();
    ivec2 m0 = fsr3ScMip0Size(rRes);
    ivec2 m1 = fsr3ScMip1Size(rRes);
    ivec2 m2 = fsr3ScMip2Size(rRes);

    vec3 srcVal = vec3(0.0);
    if (all(lessThan(rp, rRes))) {
        ivec2 rawMaskOff = fsr3RawMaskTileOff(dRes);
        float farDepth = texelFetch(scratchTex, rp + rawMaskOff, 0).b;
        vec2 scVal = vec2(0.0);

        if (frameCounter > 1) {
            vec2 mv = texelFetch(lightGuideTex, rp, 0).rg;
            vec2 invR = 1.0 / vec2(rRes);
            vec2 uv = (vec2(rp) + 0.5) * invR;
            vec2 prevReprojUv = uv + getTaaJitterPx(max(frameCounter - 1, 0)) * invR + mv;

            if (fsr3IsUvInside(prevReprojUv)) {
                int prevSide = (frameCounter & 1) ^ 1;
                ivec2 prevStateOff = fsr3StateTileOff(prevSide, dRes);
                float exposure = fsr3Exposure(exposureTex);
                ivec2 maxR = rRes - 1;
                ivec2 currBase = ivec2(floor((uv + getTaaJitterPx(frameCounter) * invR) * vec2(rRes)));
                ivec2 prevBase = ivec2(floor(prevReprojUv * vec2(rRes)));

                float a0 = loadCurrLumaClamped(currBase, ivec2( 0,  0), maxR, exposure);
                float a1 = loadCurrLumaClamped(currBase, ivec2(-1,  0), maxR, exposure);
                float a2 = loadCurrLumaClamped(currBase, ivec2( 1,  0), maxR, exposure);
                float a3 = loadCurrLumaClamped(currBase, ivec2( 0, -1), maxR, exposure);
                float a4 = loadCurrLumaClamped(currBase, ivec2( 0,  1), maxR, exposure);

                float b0 = loadPrevLumaClamped(prevBase, ivec2( 0,  0), maxR, prevStateOff, exposure);
                float b1 = loadPrevLumaClamped(prevBase, ivec2(-1,  0), maxR, prevStateOff, exposure);
                float b2 = loadPrevLumaClamped(prevBase, ivec2( 1,  0), maxR, prevStateOff, exposure);
                float b3 = loadPrevLumaClamped(prevBase, ivec2( 0, -1), maxR, prevStateOff, exposure);
                float b4 = loadPrevLumaClamped(prevBase, ivec2( 0,  1), maxR, prevStateOff, exposure);

                float diff = computeMinimumDifference(a0, a1, a2, a3, a4, b0, b1, b2, b3, b4);
                scVal = vec2(diff, (diff != 0.0) ? sign(diff) : 0.0);
            }
        }
        srcVal = vec3(scVal, farDepth);
    }

    sSrc[lid.y][lid.x] = srcVal;
    barrier();

    if ((lid.x & 1) == 0 && (lid.y & 1) == 0) {
        vec3 v0 = (sSrc[lid.y][lid.x] + sSrc[lid.y][lid.x + 1]
                 + sSrc[lid.y + 1][lid.x] + sSrc[lid.y + 1][lid.x + 1]) * 0.25;
        sMip0[lid.y >> 1][lid.x >> 1] = v0.xy;
        ivec2 px0 = rp >> 1;
        if (all(lessThan(px0, m0))) {
            imageStore(diffuseWorkImg, fsr3ScMip0Off(dRes) + px0, roundHalf(vec4(v0.xy, v0.z, 0.0)));
        }
    }
    barrier();

    if ((lid.x & 3) == 0 && (lid.y & 3) == 0) {
        int sx = lid.x >> 1;
        int sy = lid.y >> 1;
        vec2 v1 = (sMip0[sy][sx] + sMip0[sy][sx + 1]
                 + sMip0[sy + 1][sx] + sMip0[sy + 1][sx + 1]) * 0.25;
        sMip1[lid.y >> 2][lid.x >> 2] = v1;
        ivec2 px1 = rp >> 2;
        if (all(lessThan(px1, m1))) {
            imageStore(diffuseWorkImg, fsr3ScMip1Off(dRes, rRes) + px1, roundHalf(vec4(v1, 0.0, 0.0)));
        }
    }
    barrier();

    if ((lid.x & 7) == 0 && (lid.y & 7) == 0) {
        int sx = lid.x >> 2;
        int sy = lid.y >> 2;
        vec2 v2 = (sMip1[sy][sx] + sMip1[sy][sx + 1]
                 + sMip1[sy + 1][sx] + sMip1[sy + 1][sx + 1]) * 0.25;
        ivec2 px2 = rp >> 3;
        if (all(lessThan(px2, m2))) {
            imageStore(diffuseWorkImg, fsr3ScMip2Off(dRes, rRes) + px2, roundHalf(vec4(v2, 0.0, 0.0)));
        }
    }
}
