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
    float4 Finish;    // light appearance, tint, diffuse veil, expansion
    float4 Light;     // highlight position.xy, local intensity, optical rim width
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
    float dpi=Surface.z;
    float2 uv=p/max(Bounds.zw,1);
    float width=max(1,min(radius,Light.w*dpi));
    float edge=saturate(1-inset/width);

    // Snell displacement of a rounded meniscus (air to glass, n = 1.5).
    // The centre stays flat. Smoothly taper both the slope and its derivative
    // at the inner seam so a moving edge never doubles the artwork.
    float slope=edge*edge*(3-2*edge);
    float cosI=sqrt(saturate(1-slope*slope));
    float cosR=sqrt(saturate(1-slope*slope/2.25));
    float bend=.894427*slope*(cosR-cosI/1.5)/max(.001,cosI*cosR+slope*slope/1.5);
    bend=lerp(bend,edge*edge*edge*edge,Optics.w);
    float2 ray=coord-normal*bend*Optics.y;
    float2 limit=Surface.xy-1;
    float3 body=D2DSampleInputAtPosition(0,clamp(ray,1,limit)).rgb;
    float clarity=smoothstep(.12,1,edge);
    float3 color=body;
    if (clarity>0)
    {
        // Slight chromatic dispersion only in the transparent lip.
        float2 shift=normal*(.62*dpi*bend);
        float3 rim=D2DSampleInputAtPosition(1,clamp(ray,1,limit)).rgb;
        rim.r=D2DSampleInputAtPosition(1,clamp(ray+shift,1,limit)).r;
        rim.b=D2DSampleInputAtPosition(1,clamp(ray-shift,1,limit)).b;
        color=lerp(body,rim,clarity);
    }
    float luma=dot(color,float3(.2126,.7152,.0722));
    color=lerp(luma.xxx,color,Optics.z);
    // Preserve contrast of the controls across both bright and dark covers.
    float light=Finish.x;
    float contrast=lerp(smoothstep(.48,.92,luma),1-smoothstep(.12,.56,luma),light);
    float tint=Finish.y+contrast*lerp(.16,.24,Optics.w);
    color=lerp(color,light.xxx,tint*(1-.66*clarity));
    float3 veil=lerp(float3(.14,.14,.175),float3(.98,.98,1),light);
    color=lerp(color,veil,Finish.z*(1-.85*clarity));
    color*=1-.24*Finish.w;

    // Directional reflections: two opposing lights with differently shaped
    // lobes, a travelling glint and the darker inner side of the bevel.
    float2 delta=(coord-Light.xy)/dpi;
    float local=Light.z*exp2(-dot(delta,delta)/12500);
    float2 key=normalize(float2(-.48,-.92)-float2(uv.x*.32,0));
    float incidence=dot(normal,key);
    float spec=pow(saturate(incidence),5)+.64*pow(saturate(-incidence),8);
    float hair=1-smoothstep(.18,1.18,inset/dpi);
    float bevel=edge*edge;
    // Thin grazing reflection along the sides, fading into the lower edge.
    float grazing=abs(normal.x)*saturate(.36-.72*uv.y);
    float gleam=hair*(.12+.45*spec+.23*local+.22*grazing)
               +bevel*(.018+.14*spec+.09*local+.06*grazing);
    float shade=.12*saturate(-normal.y+.36)*bevel*(1-hair);
    float sheen=saturate(.44-.32*uv.x-.62*uv.y);
    color*=1-shade*Surface.w;
    color=lerp(color,1,Surface.w*saturate(gleam+sheen*lerp(.056,.22,light)));
    return float4(saturate(color),1);
}
