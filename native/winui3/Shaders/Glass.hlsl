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
    float2 Profile;   // additional player outline, luminous secondary surface
    float4 Segment;   // selected tab centre + half size, in scene pixels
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
    // Spread the bend over the shoulder of the bevel. The maximum ray
    // offset stays within Optics.y, including the clearer focus capsule.
    bend=lerp(bend,edge*edge,lerp(.30,.72,Optics.w));
    float2 ray=coord-normal*bend*Optics.y;
    // Refract the selected capsule independently of its enclosing glass.
    float tabMask=0, tabEdge=0;
    if(Segment.w>0)
    {
        float2 v=coord-Segment.xy;
        v.x-=clamp(v.x,Segment.w-Segment.z,Segment.z-Segment.w);
        float inside=Segment.w-length(v);
        tabMask=saturate(inside+.5);
        tabEdge=tabMask*saturate(1-inside/(4*dpi));
        ray-=v*.28*tabEdge*tabEdge;
    }
    float2 limit=Surface.xy-1;
    float3 body=D2DSampleInputAtPosition(0,clamp(ray,1,limit)).rgb;
    float clarity=smoothstep(.12,.94,edge)*lerp(.74,.90,Optics.w);
    float3 color=body;
    if (clarity>0)
    {
        // Slight chromatic dispersion only in the transparent lip.
        float2 shift=normal*(.32*dpi*bend);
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
    // Apply the tint after refraction, including the perimeter. Untinted
    // samples here create a bright duplicated strip of the underlying art.
    float tint=Finish.y+contrast*lerp(.25,.18,Optics.w);
    color=lerp(color,light.xxx,tint);
    float3 veil=lerp(float3(.255,.255,.29),float3(.985,.985,1),max(light,Profile.y));
    color=lerp(color,veil,Finish.z);
    color*=1-.24*Finish.w;

    // A narrow surface reflection, a shaded inner wall and a softer band
    // of transmitted light. All three follow the rounded-corner normal.
    if (edge>0 && Surface.w>0)
    {
        float2 delta=(coord-Light.xy)/dpi;
        float local=Light.z*exp2(-dot(delta,delta)/9500);
        float incidence=dot(normal,float2(-.60,-.80));
        float key=saturate(incidence)*saturate(.75-.27*uv.x-.15*uv.y);
        float bounce=saturate(-incidence)*saturate(.66+.25*uv.x+.16*uv.y);
        float spec=key*key+.76*bounce*bounce;
        float rim=saturate(.96*dpi+.5-inset);
        float luminous=Profile.y*Optics.w;
        float glint=.10+.56*spec+.14*local+.10*luminous;
        float shoulder=1-edge;
        float shadow=exp2(-120*(shoulder-.20)*(shoulder-.20));
        float caustic=exp2(-32*(shoulder-.42)*(shoulder-.42));
        float inner=slope*Surface.w;
        float brightness=dot(color,float3(.2126,.7152,.0722));
        color*=1-inner*shadow*(.18+.13*brightness+.055*bounce);
        float glow=caustic*(.044+.14*spec+.048*local+.025*luminous);
        color=lerp(color,1,inner*(rim*glint+glow+.075*spec*edge));
    }
    color=lerp(color,1-light,tabMask*lerp(.15,.105,light));
    color=lerp(color,1,.12*tabEdge*tabEdge);

    // Extra player outline: integrate the .5–1.1 pt band over this pixel.
    // Signed opacity fades from white on top to black on the bottom.
    float band=saturate(inset+.5-.5*dpi)-saturate(inset+.5-1.1*dpi);
    float vertical=uv.y*.5+.5;
    float alpha=vertical<.34 ? lerp(.24,.08,vertical/.34) :
        vertical<.63 ? lerp(.08,.015,(vertical-.34)/.29) : lerp(.015,-.06,(vertical-.63)/.37);
    color=lerp(color,step(0,alpha),abs(alpha)*band*Profile.x*Surface.w);
    return float4(saturate(color),1);
}
