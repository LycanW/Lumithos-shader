#ifndef FX_LIB_FSR_HISTORY_LAYOUT_GLSL
#define FX_LIB_FSR_HISTORY_LAYOUT_GLSL

// taaHistImg (3x3 display tiles, persistent):
//   Row 0: [0]=InternalColor+Lock even, [1]=InternalColor+Lock odd, [2]=RCAS final HDR
//   Row 1: [0]=LumaHistory even (rRes), [1]=LumaHistory odd (rRes), [2]=NewLocks (dRes)
//   Row 2: [0]=CurrLuma+Accum even (rRes), [1]=CurrLuma+Accum odd (rRes)
//   At 1:1 with LUMI_FSR_NATIVE_AA, NewLocks use the state tiles' blue channel instead.
ivec2 fsr3HistTileOff(int side, ivec2 dRes)       { return ivec2(side * dRes.x, 0); }
ivec2 fsr3RcasTileOff(ivec2 dRes)                 { return ivec2(2 * dRes.x, 0); }
ivec2 fsr3LumaHistTileOff(int side, ivec2 dRes)   { return ivec2(side * dRes.x, dRes.y); }
ivec2 fsr3NewLocksTileOff(ivec2 dRes)             { return ivec2(2 * dRes.x, dRes.y); }
ivec2 fsr3StateTileOff(int side, ivec2 dRes)      { return ivec2(side * dRes.x, 2 * dRes.y); }

#endif
