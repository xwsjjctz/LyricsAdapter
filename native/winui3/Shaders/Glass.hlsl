// SPDX-License-Identifier: GPL-3.0-only
// Continuous form of scripts/generateGlassLens.cpp, so the radius and the
// refracting edge can follow a resizing panel without rebuilding an atlas.
#define D2D_INPUT_COUNT 2
#define D2D_INPUT0_COMPLEX
#define D2D_INPUT1_COMPLEX
#define D2D_REQUIRES_SCENE_POSITION
#include "d2d1effecthelpers.hlsli"

cbuffer Parameters : register(b0)
{
    float4 Bounds;    // center.xy and half extents in physical pixels
    float4 Optics;    // radius, depth, saturation, clear material
    float4 Surface;   // scene size, dpi scale, edge highlight
};

D2D_PS_ENTRY(main)
{
    float2 coord=D2DGetScenePosition().xy;
    float2 p=coord-Bounds.xy;
    float radius=max(Optics.x,1);
    float2 d=abs(p)-Bounds.zw+radius;
    float2 q=max(d,0);
    float distance=length(q);
    float inset=radius-distance-min(max(d.x,d.y),0);
    float2 normal=sign(p)*(distance>.0001?q/max(.0001,distance):float2(step(d.y,d.x),step(d.x,d.y)));
    float edge=saturate(1-inset/min(radius,lerp(20,22,Optics.w)*Surface.z));
    float slope=smoothstep(0,1,edge);
    float bend=tan(asin(slope)-asin(slope/1.5))*.894427;
    bend=lerp(bend,edge*edge*edge*edge,Optics.w);
    float2 pos=clamp(coord-normal*bend*Optics.y,1,Surface.xy-1);
    float3 body=D2DSampleInputAtPosition(0,pos).rgb;
    float3 rim=D2DSampleInputAtPosition(1,pos).rgb;
    float3 rgb=lerp(body,rim,edge*edge*edge);
    rgb=lerp(dot(rgb,float3(.2126,.7152,.0722)).xxx,rgb,Optics.z);
    float spec=pow(abs(dot(normal,float2(-.47,-.882))),5);
    rgb+=edge*edge*(.018+.14*spec)*Surface.w;
    return float4(saturate(rgb),1);
}
