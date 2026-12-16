// Based on Ray Tracing - Primitives, Reinder Nijhoff (2019), MIT.
// https://www.shadertoy.com/view/tl23Rm
// Intersection references: https://iquilezles.org/articles/intersectors
// All geometry in this pass is procedural DXR geometry, not polygon proxies.
Shader "Hidden/RayTracingPrimitives/Demo"
{
    Properties
    {
        [HideInInspector] _MainTex ("Accumulated DXR image", 2D) = "black" {}
        [HideInInspector] _DemoSkyCube ("Captured skybox", Cube) = "" {}
    }

    SubShader
    {
        Pass
        {
            Name "PrimitivesDXR"
            Tags { "LightMode" = "RayTracing" }

            HLSLPROGRAM
            #pragma raytracing primitives
            #pragma multi_compile_local RAY_TRACING_PROCEDURAL_GEOMETRY

            struct Payload
            {
                float3 normal;
                float distance;
                uint material;
            };

            struct Attributes
            {
                float2 normalOct;
            };

            // Eight-byte attributes, matching the size of triangle attributes.
            float2 SignNotZero(float2 v)
            {
                return float2(v.x >= 0.0 ? 1.0 : -1.0,v.y >= 0.0 ? 1.0 : -1.0);
            }

            float2 EncodeNormal(float3 n)
            {
                n /= abs(n.x)+abs(n.y)+abs(n.z);
                return n.z >= 0.0 ? n.xy : (1.0-abs(n.yx))*SignNotZero(n.xy);
            }

            float3 DecodeNormal(float2 e)
            {
                float3 n = float3(e,1.0-abs(e.x)-abs(e.y));
                if (n.z < 0.0)
                    n.xy = (1.0-abs(n.yx))*SignNotZero(n.xy);
                return normalize(n);
            }

            #if defined(RAY_TRACING_PROCEDURAL_GEOMETRY)
            static const float INF = 1e20;

            struct Hit
            {
                float t;
                float3 n;
            };

            void Accept(float t, float3 n, float lo, inout Hit h)
            {
                if (t >= lo && t < h.t)
                {
                    h.t = t;
                    h.n = normalize(n);
                }
            }

            // a*t^2 + 2*b*t + c = 0; supports linear degeneracy.
            float2 Quadratic(float a, float b, float c)
            {
                if (abs(a) < 1e-10)
                    return abs(b) < 1e-10 ? float2(INF, INF) : (-c / (2.0*b)).xx;
                float d = b*b-a*c;
                if (d < 0.0)
                    return float2(INF, INF);
                float q = -b-(b >= 0.0 ? 1.0 : -1.0)*sqrt(d);
                if (abs(q) < 1e-12)
                    return (-b/a).xx;
                float2 r = float2(q/a, c/q);
                return float2(min(r.x,r.y),max(r.x,r.y));
            }

            void Ellipsoid(float3 o, float3 d, float3 radius, float lo, inout Hit h)
            {
                float3 p = o/radius;
                float3 v = d/radius;
                float2 roots = Quadratic(dot(v,v),dot(p,v),dot(p,p)-1.0);
                [unroll] for (int i=0; i<2; ++i)
                    Accept(roots[i],(o+roots[i]*d)/(radius*radius),lo,h);
            }

            bool Slab(float3 o, float3 d, float3 e, out float nearT, out float farT)
            {
                nearT = -INF;
                farT = INF;
                [unroll] for (int i=0; i<3; ++i)
                {
                    if (abs(d[i]) < 1e-9)
                    {
                        if (abs(o[i]) > e[i])
                            return false;
                    }
                    else
                    {
                        float a = (-e[i]-o[i])/d[i];
                        float b = ( e[i]-o[i])/d[i];
                        nearT = max(nearT,min(a,b));
                        farT = min(farT,max(a,b));
                    }
                }
                return nearT <= farT;
            }

            float3 BoxNormal(float3 p, float3 e)
            {
                float3 k = abs(p)/e;
                if (k.x >= k.y && k.x >= k.z)
                    return float3(sign(p.x),0,0);
                if (k.y >= k.z)
                    return float3(0,sign(p.y),0);
                return float3(0,0,sign(p.z));
            }

            void Box(float3 o, float3 d, float3 e, float lo, inout Hit h)
            {
                float a;
                float b;
                if (!Slab(o,d,e,a,b))
                    return;
                Accept(a,BoxNormal(o+a*d,e),lo,h);
                Accept(b,BoxNormal(o+b*d,e),lo,h);
            }

            // Exact rounded box: between face-plane crossings the implicit
            // equation dot(max(abs(p)-e,0), max(abs(p)-e,0)) = r^2 is quadratic.
            void RoundedBox(float3 o, float3 d, float3 e, float r, float lo, inout Hit h)
            {
                float a;
                float b;
                if (!Slab(o,d,e+r,a,b))
                    return;
                a = max(a,lo);
                b = min(b,h.t);
                if (a > b)
                    return;
                float cuts[8];
                cuts[0] = a;
                cuts[7] = b;
                [unroll] for (int k=0; k<3; ++k)
                {
                    cuts[1+2*k] = abs(d[k]) > 1e-9 ? clamp((-e[k]-o[k])/d[k],a,b) : a;
                    cuts[2+2*k] = abs(d[k]) > 1e-9 ? clamp(( e[k]-o[k])/d[k],a,b) : a;
                }
                [unroll] for (int j=1; j<7; ++j)
                {
                    [unroll] for (int k=1; k<7-j+1; ++k)
                    {
                        float x = min(cuts[k],cuts[k+1]);
                        cuts[k+1] = max(cuts[k],cuts[k+1]);
                        cuts[k] = x;
                    }
                }
                [loop] for (int j=0; j<7; ++j)
                {
                    float l = cuts[j];
                    float u = cuts[j+1];
                    float3 p = o+d*((l+u)*0.5);
                    float3 mask = step(e,abs(p));
                    float3 q = (o+l*d-sign(p)*e)*mask;
                    float3 v = d*mask;
                    float2 roots = Quadratic(dot(v,v),dot(q,v),dot(q,q)-r*r);
                    [unroll] for (int i=0; i<2; ++i)
                    {
                        float t = l+roots[i];
                        if (t >= l-1e-6 && t <= u+1e-6 && t >= lo && t < h.t)
                        {
                            float3 pos = o+t*d;
                            Accept(t,sign(pos)*max(abs(pos)-e,0.0),lo,h);
                        }
                    }
                }
            }

            // Cylinder, truncated cone, capsule and rounded cone share an axis.
            // For a rounded cone the lateral surface is tangent to both spheres.
            void Axial(float3 o, float3 d, float3 pa, float3 pb, float ra, float rb,
                       bool rounded, float lo, inout Hit h)
            {
                float3 axis = pb-pa;
                float lengthAxis = length(axis);
                float3 n = axis/lengthAxis;
                float3 p = o-pa;
                float y = dot(p,n);
                float dy = dot(d,n);
                float3 q = p-y*n;
                float3 v = d-dy*n;
                float slope = (rb-ra)/lengthAxis;
                float y0 = 0.0;
                float y1 = lengthAxis;
                float baseRadius = ra;
                if (rounded)
                {
                    float s = sqrt(1.0-slope*slope);
                    y0 = -ra*slope;
                    y1 = lengthAxis-rb*slope;
                    baseRadius = ra/s;
                    slope /= s;
                }
                float r = baseRadius+slope*y;
                float dr = slope*dy;
                float2 roots = Quadratic(dot(v,v)-dr*dr,dot(q,v)-r*dr,dot(q,q)-r*r);
                [unroll] for (int i=0; i<2; ++i)
                {
                    float t = roots[i];
                    float axial = y+t*dy;
                    if (axial >= y0 && axial <= y1)
                        Accept(t,q+t*v-n*slope*(r+t*dr),lo,h);
                }
                if (rounded)
                {
                    [unroll] for (int cap=0; cap<2; ++cap)
                    {
                        float3 oc = cap == 0 ? o-pa : o-pb;
                        float rad = cap == 0 ? ra : rb;
                        roots = Quadratic(dot(d,d),dot(oc,d),dot(oc,oc)-rad*rad);
                        [unroll] for (int i=0; i<2; ++i)
                        {
                            float t = roots[i];
                            float axial = y+t*dy;
                            if (cap == 0 ? axial <= y0 : axial >= y1)
                                Accept(t,oc+t*d,lo,h);
                        }
                    }
                }
                else if (abs(dy) > 1e-9)
                {
                    float t = -y/dy;
                    if (dot(q+t*v,q+t*v) <= ra*ra)
                        Accept(t,-n,lo,h);
                    t = (lengthAxis-y)/dy;
                    if (dot(q+t*v,q+t*v) <= rb*rb)
                        Accept(t,n,lo,h);
                }
            }

            float SignedCbrt(float x)
            {
                return sign(x)*pow(abs(x),1.0/3.0);
            }

            // Sorted real roots of the monic cubic x^3+a*x^2+b*x+c.
            float3 Cubic(float a, float b, float c)
            {
                float p = b-a*a/3.0;
                float q = (2.0*a*a*a/27.0)-(a*b/3.0)+c;
                float disc = q*q*0.25+p*p*p/27.0;
                if (disc >= 0.0 || p >= 0.0)
                {
                    float s = sqrt(max(disc,0.0));
                    float x = SignedCbrt(-q*0.5+s)+SignedCbrt(-q*0.5-s)-a/3.0;
                    return x.xxx;
                }
                float m = 2.0*sqrt(-p/3.0);
                float phi = acos(clamp(-q/(2.0*sqrt(-p*p*p/27.0)),-1.0,1.0))/3.0;
                float3 x = m*cos(phi+float3(0.0,2.09439510239,4.18879020479))-a/3.0;
                float mn = min(x.x,min(x.y,x.z));
                float mx = max(x.x,max(x.y,x.z));
                return float3(mn,x.x+x.y+x.z-mn-mx,mx);
            }

            float QuarticValue(float4 c, float a, float t)
            {
                return (((a*t+c.x)*t+c.y)*t+c.z)*t+c.w;
            }

            // Split at the roots of the derivative, then solve each monotone
            // interval. This is polynomial root isolation, NOT ray marching.
            float QuarticFirst(float a, float4 c, float lo, float hi)
            {
                float3 critical = Cubic(0.75*c.x/a,0.5*c.y/a,0.25*c.z/a);
                float4 ends = float4(clamp(critical,lo,hi),hi);
                float l = lo;
                float fl = QuarticValue(c,a,l);
                [loop] for (int i=0; i<4; ++i)
                {
                    float r = ends[i];
                    float fr = QuarticValue(c,a,r);
                    if (abs(fl) < 1e-10)
                        return l;
                    if ((fl < 0.0) != (fr < 0.0) || abs(fr) < 1e-10)
                    {
                        [loop] for (int j=0; j<24; ++j)
                        {
                            float mid = (l+r)*0.5;
                            float fm = QuarticValue(c,a,mid);
                            if ((fm < 0.0) == (fl < 0.0))
                            {
                                l = mid;
                                fl = fm;
                            }
                            else
                                r = mid;
                        }
                        return (l+r)*0.5;
                    }
                    l = r;
                    fl = fr;
                }
                return INF;
            }

            // Torus (axis Z, as in Shadertoy), Goursat and fourth-power sphere.
            void QuarticShape(float3 o, float3 d, uint id, float lo, inout Hit h)
            {
                float radius = id == 6 ? 0.251 : 0.5;
                float shift = -dot(o,d)/dot(d,d);
                float3 p = o+shift*d;
                float span2 = radius*radius-dot(p,p);
                if (span2 < 0.0)
                    return;
                float span = sqrt(span2/dot(d,d));
                float l = max(lo-shift,-span);
                float u = min(h.t-shift,span);
                if (l > u)
                    return;
                float a;
                float4 c;
                if (id == 6)
                {
                    float R2 = 0.2*0.2;
                    float r2 = 0.05*0.05;
                    float A = dot(d,d);
                    float B = 2.0*dot(p,d);
                    float C = dot(p,p)+R2-r2;
                    a = A*A;
                    c = float4(2.0*A*B,B*B+2.0*A*C-4.0*R2*dot(d.xy,d.xy),
                               2.0*B*C-8.0*R2*dot(p.xy,d.xy),C*C-4.0*R2*dot(p.xy,p.xy));
                }
                else
                {
                    float3 p2 = p*p;
                    float3 d2 = d*d;
                    float beta = id == 10 ? 0.2*0.2 : 0.0;
                    float alpha = id == 10 ? pow(0.16,4.0) : -pow(0.225,4.0);
                    a = dot(d2,d2);
                    c = float4(4.0*dot(p,d2*d),6.0*dot(p2,d2)-beta*dot(d,d),
                               4.0*dot(p2*p,d)-2.0*beta*dot(p,d),dot(p2,p2)-beta*dot(p,p)+alpha);
                }
                float t = QuarticFirst(a,c,l,u);
                if (t == INF)
                    return;
                float3 pos = p+t*d;
                float3 n = pos*pos*pos;
                if (id == 6)
                    n = pos*(dot(pos,pos)-0.05*0.05-0.2*0.2*float3(1,1,-1));
                else if (id == 10)
                    n = 4.0*n-2.0*pos*0.2*0.2;
                Accept(t+shift,n,lo,h);
            }

            void Triangle(float3 o, float3 d, float3 a, float3 b, float3 c, float lo, inout Hit h)
            {
                float3 e = b-a;
                float3 f = c-a;
                float3 n = cross(e,f);
                float det = dot(d,n);
                if (abs(det) < 1e-9)
                    return;
                float3 q = cross(o-a,d);
                float u = -dot(q,f)/det;
                float v = dot(q,e)/det;
                if (u >= 0.0 && v >= 0.0 && u+v <= 1.0)
                    Accept(-dot(n,o-a)/det,-n,lo,h);
            }

            void Tetrahedron(float3 o, float3 d, float lo, inout Hit h)
            {
                float3 a = float3(-0.28867513459,0,0);
                float3 b = float3(0.14433756730,0,0.25);
                float3 c = float3(0.14433756730,0,-0.25);
                float3 e = float3(0,0.41079191812,0);
                Triangle(o,d,a,b,c,lo,h);
                Triangle(o,d,a,e,b,lo,h);
                Triangle(o,d,c,e,a,lo,h);
                Triangle(o,d,b,e,c,lo,h);
            }

            float3 Rotate(float3 p, float angle)
            {
                float s = sin(angle);
                float c = cos(angle);
                return float3(c*p.x-s*p.z,p.y,s*p.x+c*p.z);
            }

            [shader("intersection")]
            void IntersectionMain()
            {
                // One AABB per primitive in a single BLAS. The index selects
                // the equation ONLY for the candidate selected by DXR traversal.
                uint id = PrimitiveIndex()+1;
                float3 o = ObjectRayOrigin();
                float3 d = ObjectRayDirection();
                float lo = RayTMin();
                Hit h;
                h.t = RayTCurrent();
                h.n = 0.0;
                float previous = h.t;
                switch (id)
                {
                    case 1:
                        if (d.y < -1e-8)
                            Accept(-o.y/d.y,float3(0,1,0),lo,h);
                        break;
                    case 2:
                        Box(o-float3(1,.25,0),d,.25.xxx,lo,h);
                        break;
                    case 3:
                        Ellipsoid(o-float3(0,.25,0),d,.25.xxx,lo,h);
                        break;
                    case 4:
                        Axial(o,d,float3(2.1,.1,-2),float3(1.9,.5,-1.9),.08,.08,false,lo,h);
                        break;
                    case 5:
                        Axial(o-float3(1,.1,-2),d,float3(0,0,0),float3(0,.4,0),.1,.1,false,lo,h);
                        break;
                    case 6:
                        QuarticShape(o-float3(0,.25,1),d,id,lo,h);
                        break;
                    case 7:
                        Axial(o-float3(1,0,-1),d,float3(-.1,.1,-.1),float3(.2,.4,.2),.1,.1,true,lo,h);
                        break;
                    case 8:
                        Axial(o-float3(2,.2,0),d,float3(.1,0,0),float3(-.1,.3,.1),.15,.05,false,lo,h);
                        break;
                    case 9:
                        RoundedBox(o-float3(0,.25,-2),d,float3(.15,.125,.15),.045,lo,h);
                        break;
                    case 10:
                        QuarticShape(o-float3(1,.275,1),d,id,lo,h);
                        break;
                    case 11:
                        Ellipsoid(o-float3(-1,.3,0),d,float3(.2,.25,.05),lo,h);
                        break;
                    case 12:
                        Axial(o-float3(2,.2,-1),d,float3(.1,0,0),float3(-.1,.3,.1),.15,.05,true,lo,h);
                        break;
                    case 13:
                        Axial(o-float3(-1,.2,-2),d,float3(0,.3,0),float3(0,0,0),.1,.2,true,lo,h);
                        break;
                    case 14:
                        Tetrahedron(o-float3(2,.09,1),d,lo,h);
                        break;
                    case 15:
                        QuarticShape(o-float3(-1,.275,-1),d,id,lo,h);
                        break;
                    case 16:
                        Box(Rotate(o-float3(0,.25,-1),.78539816339),Rotate(d,.78539816339),float3(.1,.2,.1),lo,h);
                        h.n = Rotate(h.n,-.78539816339);
                        break;
                }
                if (h.t < previous)
                {
                    Attributes attr;
                    attr.normalOct = EncodeNormal(h.n);
                    ReportHit(h.t,0,attr);
                }
            }
            #endif

            [shader("closesthit")]
            void ClosestHitMain(inout Payload payload : SV_RayPayload, Attributes attr : SV_IntersectionAttributes)
            {
                payload.normal = DecodeNormal(attr.normalOct);
                payload.distance = RayTCurrent();
                payload.material = PrimitiveIndex()+1;
            }
            ENDHLSL
        }

        Pass
        {
            Name "Display"
            Cull Off
            ZWrite Off
            ZTest Always
            CGPROGRAM
            #pragma vertex vert_img
            #pragma fragment Fragment
            #include "UnityCG.cginc"
            sampler2D _MainTex;
            float4 Fragment(v2f_img i) : SV_Target
            {
                float3 c = max(0.0,tex2D(_MainTex,i.uv).rgb-0.004);
                c = (c*(6.2*c+0.5))/(c*(6.2*c+1.7)+0.06);
                #ifndef UNITY_COLORSPACE_GAMMA
                c = GammaToLinearSpace(c);
                #endif
                return float4(c,1);
            }
            ENDCG
        }

        Pass
        {
            Name "SkyPanorama"
            Cull Off
            ZWrite Off
            ZTest Always
            CGPROGRAM
            #pragma vertex vert_img
            #pragma fragment Fragment
            #include "UnityCG.cginc"
            samplerCUBE _DemoSkyCube;

            float4 Fragment(v2f_img i) : SV_Target
            {
                float longitude = (i.uv.x-0.5)*6.28318530718;
                float latitude = (i.uv.y-0.5)*3.14159265359;
                float c = cos(latitude);
                float3 direction = float3(c*cos(longitude),sin(latitude),c*sin(longitude));
                return float4(texCUBE(_DemoSkyCube,direction).rgb,1);
            }
            ENDCG
        }
    }
    Fallback Off
}
