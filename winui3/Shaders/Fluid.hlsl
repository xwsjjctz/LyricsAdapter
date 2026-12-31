// SPDX-License-Identifier: GPL-3.0-only
// Native Direct2D mesh sampling. Input 0 is the graded colour field, input 1
// is a half-float inverse coordinate map, both rebuilt only on artwork changes.
#define D2D_INPUT_COUNT 2
#define D2D_INPUT0_COMPLEX
#define D2D_INPUT1_COMPLEX
#define D2D_REQUIRES_SCENE_POSITION
#include "d2d1effecthelpers.hlsli"

cbuffer Parameters : register(b0)
{
    float2 Size;
    float2 Rotation;
    float Energy;
};

D2D_PS_ENTRY(main)
{
    float2 pixel=D2DGetScenePosition().xy;
    // Crop the square mesh instead of stretching it at a different aspect.
    float2 view=(pixel-Size*.5)/max(Size.x,Size.y)+.5;
    float2 map=D2DSampleInputAtPosition(1,clamp(view*128,.5,127.5)).rg;
    float2 relative=map-float2(.20,.20);
    float2 rotated=float2(dot(relative,float2(Rotation.x,-Rotation.y)),dot(relative,Rotation.yx));
    float2 uv=.5+rotated*(1-.2*Energy);
    float2 mirrored=1-abs(frac(.5*uv)*2-1);
    float3 rgb=D2DSampleInputAtPosition(0,clamp(mirrored*32,.5,31.5)).rgb;
    float2 offset=view-.5;
    rgb*=1-.05*Energy-.28*dot(offset,offset);
    // Subtle per-pixel dithering keeps smooth areas free of large colour steps.
    float grain=frac(47.31*frac(dot(floor(pixel),float2(.0637,.0071))));
    return float4(rgb+(grain-.5)/255,1);
}
