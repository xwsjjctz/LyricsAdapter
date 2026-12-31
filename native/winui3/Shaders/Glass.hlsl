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
    float4 Optics;    // corner extent, depth, saturation, clear material
    float4 Surface;   // scene size, dpi scale, edge highlight
    float4 Finish;    // light appearance, tint, diffuse veil, expansion
    float4 Light;     // highlight position.xy, local intensity, optical rim width
    float2 Profile;   // additional player outline, luminous secondary surface
    float4 Segment;   // selected tab centre + half size, in scene pixels
};

// Same continuous corner as Paint.PanelShape. The gradient of the cubic
// norm gives the optical normal and converts inset to local pixel units.
float panelInset(float2 p, float2 halfSize, float extent, out float2 normal)
{
    float2 d=abs(p)-halfSize+extent;
    if (min(d.x,d.y)<=0)
    {
        normal=sign(p)*(d.x>d.y ? float2(1,0) : float2(0,1));
        return extent-max(d.x,d.y);
    }
    float2 square=d*d;
    float norm=pow(max(dot(square,d),1e-9),1.0/3.0);
    float inverse=rsqrt(max(dot(square,square),1e-12));
    normal=sign(p)*square*inverse;
    return (extent-norm)*norm*norm*inverse;
}

D2D_PS_ENTRY(main)
{
    float2 coord=D2DGetScenePosition().xy;
    float2 p=coord-Bounds.xy;
    float radius=max(Optics.x,1);
    float2 normal;
    float inset=panelInset(p,Bounds.zw,radius,normal);
    float dpi=Surface.z;
    float2 uv=p/max(Bounds.zw,1);
    float width=max(1,min(radius,Light.w*dpi));
    float edge=saturate(1-inset/width);

    // Snell displacement of a rounded meniscus (air to glass, n = 1.5).
    // The centre stays flat. Smoothly taper both the slope and its derivative
    // at the inner seam so a moving edge never doubles the artwork.
    float slope=edge*edge*(3-2*edge);
    // A retained highlight needs only the optical profile. Its gradient
    // moves on the compositor without sampling either blurred input again.
    if (Light.z < 0)
    {
        float rim=saturate(.82*dpi+.5-inset);
        float sky=saturate(.5-dot(normal,float2(.13,.46)));
        float base=slope*(rim*(.095+.14*sky+.05*Profile.y)+.025*sky);
        float alpha=slope*(.042*rim+.014)/max(.5,1-base);
        return alpha.xxxx;
    }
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
        float2 tabNormal;
        float inside=panelInset(coord-Segment.xy,Segment.zw,min(Segment.z,Segment.w),tabNormal);
        tabMask=saturate(inside+.5);
        tabEdge=tabMask*saturate(1-inside/(4*dpi));
        ray-=tabNormal*Segment.w*.22*tabEdge*tabEdge;
    }
    float2 limit=Surface.xy-1;
    float3 body=D2DSampleInputAtPosition(0,clamp(ray,1,limit)).rgb;
    // Fade clarity beyond the refracting lip without widening the bend.
    float blendWidth=min(1.6*width,min(Bounds.z,Bounds.w));
    float clarity=(1-smoothstep(0,blendWidth,inset))*lerp(.74,.90,Optics.w);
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

    // Broad overhead light. Borrow colour from the blurred scene so that
    // the bevel responds to the artwork without a pair of white hotspots.
    if (edge>0 && Surface.w>0)
    {
        float2 delta=(coord-Light.xy)/dpi;
        float local=Light.z*exp2(-dot(delta,delta)/16500);
        float sky=saturate(.5-dot(normal,float2(.13,.46)));
        float rim=saturate(.82*dpi+.5-inset);
        float luminous=Profile.y*Optics.w;
        float glint=.095+.14*sky+.042*local+.05*luminous;
        float shoulder=1-edge;
        float shadow=exp2(-64*(shoulder-.23)*(shoulder-.23));
        float inner=slope*Surface.w;
        float brightness=dot(color,float3(.2126,.7152,.0722));
        color*=1-inner*shadow*(.07+.11*brightness+.045*(1-sky));
        float3 reflection=lerp(float3(1,1,1),body,.26);
        color=lerp(color,reflection,inner*(rim*glint+.025*sky+.014*local));
    }
    color=lerp(color,1-light,tabMask*lerp(.15,.105,light));
    color=lerp(color,1,.075*tabEdge*tabEdge);

    // Extra player outline: integrate the .5–1.1 pt band over this pixel.
    // Signed opacity fades from white on top to black on the bottom.
    float band=saturate(inset+.5-.5*dpi)-saturate(inset+.5-1.1*dpi);
    float vertical=uv.y*.5+.5;
    float alpha=vertical<.34 ? lerp(.24,.08,vertical/.34) :
        vertical<.63 ? lerp(.08,.015,(vertical-.34)/.29) : lerp(.015,-.06,(vertical-.63)/.37);
    color=lerp(color,step(0,alpha),.55*abs(alpha)*band*Profile.x*Surface.w);
    return float4(saturate(color),1);
}
