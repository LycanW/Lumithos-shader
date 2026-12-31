#ifndef LUMI_IRIS_INPUTS_GLSL
#define LUMI_IRIS_INPUTS_GLSL

// ---- Standard Iris Uniforms ----
uniform int   frameCounter;
uniform float frameTime;
uniform float frameTimeCounter;
uniform float viewWidth;
uniform float viewHeight;
uniform float near;
uniform float far;
#ifdef DISTANT_HORIZONS
uniform float dhFarPlane;
uniform int dhRenderDistance;
#endif
#ifdef VOXY
uniform int vxRenderDistance;
#endif
uniform float rainStrength;
uniform float wetness;
uniform int   isEyeInWater;
uniform ivec2 eyeBrightnessSmooth;
uniform int   heldItemId;
uniform int   heldBlockLightValue;
uniform int   heldItemId2;
uniform int   heldBlockLightValue2;
uniform float sunAngle;
uniform float shadowAngle;
uniform int   worldTime;
uniform int   worldDay;
uniform ivec2 atlasSize;
uniform ivec3 cameraPositionInt;
uniform ivec3 previousCameraPositionInt;
uniform vec3  cameraPosition;
uniform vec3  cameraPositionFract;
uniform vec3  previousCameraPositionFract;
uniform vec3  cameraVelocity;
uniform vec3  sunPosition;
uniform vec3  moonPosition;
uniform vec3  shadowLightPosition;
uniform mat4  gbufferModelView;
uniform mat4  gbufferModelViewInverse;
uniform mat4  gbufferProjection;
uniform mat4  gbufferProjectionInverse;
uniform mat4  gbufferPreviousModelView;
uniform mat4  gbufferPreviousProjection;
uniform mat4  shadowModelView;
uniform mat4  shadowModelViewInverse;
uniform mat4  shadowProjection;
uniform mat4  shadowProjectionInverse;

// ---- Standard Samplers ----
uniform sampler2D  colortex0;
uniform usampler2D colortex1;
uniform usampler2D colortex2;
uniform sampler2D  colortex3;
uniform sampler2D  colortex4;
uniform sampler2D  colortex5;
uniform sampler2D  depthtex0;
uniform sampler2D  depthtex1;
uniform sampler2D  shadowtex0;
uniform sampler2D  shadowtex1;
uniform sampler2D  shadowcolor0;
uniform sampler2D  colortex14; // World blue layer
uniform sampler2D  colortex15; // Hand blue layer
uniform sampler2D  lumiBlockAtlas;
uniform sampler2D  lumiSpecAtlas;

#endif
