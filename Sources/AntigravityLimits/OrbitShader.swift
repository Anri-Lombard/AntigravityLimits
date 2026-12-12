// Kept in the binary so the SwiftPM executable and signed app share the same Metal program.
enum OrbitShader {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Scene {
        float4 viewport; // pixel width, height, time, remaining fraction
        float4 pose;     // horizontal and vertical rotation, palette, light background
    };

    vertex float4 vertexMain(uint id [[vertex_id]]) {
        return float4(float2((id << 1) & 2, id & 2) * 2.0 - 1.0, 0, 1);
    }
    float sq(float x) { return x*x; }
    float gauss(float x, float w) { return exp(-sq(x/w)); }
    float hash(float2 p) {
        float3 p3 = fract(float3(p.xyx) * float3(.1031,.1030,.0973));
        p3 += dot(p3,p3.yzx+33.33);
        return fract((p3.x+p3.y)*p3.z);
    }
    float2 rotate(float2 p, float angle) {
        float c = cos(angle), s = sin(angle);
        return float2(c*p.x - s*p.y, s*p.x + c*p.y);
    }
    float3 sky(float3 r, float3 ice, float3 rim) {
        // Reflected strip lights and a large overhead softbox.
        float3 rgb = float3(.012,.022,.06) + (.18 + .21*r.y)*rim;
        rgb += (.10 + .20*smoothstep(.05,.9,r.y))*ice;
        rgb += float3(.9,.99,1.) * gauss(r.y-.78+.15*r.x,.075) * smoothstep(.22,-.35,r.x);
        rgb += ice * 1.3 * gauss(r.x-.83,.075) * gauss(r.y-.05,.48);
        rgb += rim * 1.7 * gauss(r.y+.8,.07);
        return rgb;
    }
    float3 bubble(float3 n, float3 light, float3 color) {
        float diffuse = saturate(dot(n,light));
        float spec = pow(saturate(dot(n,normalize(light+float3(0,0,1)))),32.);
        return color * (.27 + .75*diffuse) + spec + .42 * pow(1.-n.z,2.);
    }

    fragment float4 fragmentMain(float4 pos [[position]], constant Scene& s [[buffer(0)]]) {
        float2 size = s.viewport.xy;
        float scale = min(size.x/3.24, size.y/2.36);
        float2 p = (pos.xy - .5*size) * float2(1,-1)/scale;
        float t=s.viewport.z, f=saturate(s.viewport.w), yaw=s.pose.x, pitch=s.pose.y;
        float purple=s.pose.z, day=s.pose.w;
        float aa=1.0/scale;
        float3 ice=mix(float3(.28,1.,.89),float3(.62,.67,1.),purple);
        float3 rim=mix(float3(.014,.39,.71),float3(.39,.14,.99),purple);
        float3 deep=mix(float3(.008,.085,.136),float3(.072,.04,.20),purple);
        float3 accent=mix(float3(.06,.68,.61),float3(.49,.29,.96),purple);
        float3 light=normalize(float3(-.54+.22*sin(yaw),.72+.15*pitch,.55));
        float d=length(p);
        float edgeFade=1.-smoothstep(.86,1.,max(abs(p.x)*2.*scale/size.x,abs(p.y)*2.*scale/size.y));
        float halo=(gauss(d-1.,.32)*.24+gauss(d-1.,.07)*.18)*edgeFade;
        float4 pixel=float4(accent * halo,halo);
        float2 grid = p*9. + float2(yaw*.6,pitch*.55);
        float sparkle=hash(floor(grid));
        float speck = gauss(length(fract(grid)-.5),.036) * step(.69,sparkle)
                      * (.6+.32*sin(2.*t+sparkle*70.))*edgeFade;
        pixel += float4(mix(ice,accent,day),1)*speck;

        // Orthographic camera. The positive quadratic root is the near glass surface.
        float roll=.31 + .13*sin(yaw) + .027*sin(.52*t);
        float tilt=clamp(.36+.17*pitch+.043*sin(.58*t),.18,.63);
        float2 q=rotate(p,-roll);
        float3 orbit=float3(q.x,q.y,-q.y/tan(tilt));
        float ringRadius=length(orbit);
        float angle=atan2(-q.y/sin(tilt),q.x);
        float3 n=float3(p,sqrt(saturate(1.-d*d)));
        if(d<1.+aa) {
            float3 ray=float3(0,0,-1);
            float3 refraction=refract(ray,n,.755);
            float3 exitPoint=n - 2.*dot(refraction,n)*refraction;
            float3 reflection=reflect(ray,n);
            reflection.xz=rotate(reflection.xz,.26*sin(yaw));
            float fresnel=.035+.84*pow(1.-n.z,3.2);
            float3 air=mix(deep*.54,deep*1.34+.10*ice,smoothstep(-.35,1.,n.y));
            air+=rim*(.12+.28*saturate(-n.x))*gauss(d-.91,.087);
            air+=.28*ice*pow(saturate(dot(n,light)),7.);
            air+=.12*ice*gauss(length(exitPoint.xy-float2(.06,-.58)),.18);
            // In daylight, clear glass picks up the pale surroundings and a tinted rim.
            float3 pearl=mix(float3(.73,.95,.99),float3(.85,.85,1.),purple);
            float3 ink=mix(float3(.015,.36,.47),float3(.24,.16,.63),purple);
            float3 porcelain=mix(pearl,float3(.995,.998,1.),.36+.37*p.y);
            porcelain-=gauss(d-.91,.105)*(.21-.12*p.y)*(1.-ink);
            air=mix(air,porcelain,day);
            float3 color=air;

            // A gently moving surface clipped by the inner sphere. The wave amplitude
            // vanishes at both extremes so an empty vessel always looks empty.
            float2 inner=p/.944;
            float radius=length(inner);
            float front=sqrt(saturate(1.-radius*radius));
            float amount=f*(1.-f)*4.;
            float h=2.*f-1.;
            float2 waveUV=rotate(float2(inner.x,front),yaw);
            float wave=amount*(.039*sin(4.7*waveUV.x+1.35*t)+.023*sin(7.*inner.x-1.90*t+2.5*front)
                       +.012*cos(13.*waveUV.y+t*1.3));
            float zSlope=.12+.045*pitch;
            float crest=h+wave;
            float low=crest-zSlope*front;
            float high=crest+zSlope*front;
            float wet=f <= 0. ? 0. : smoothstep(-aa,aa,high-inner.y)*smoothstep(-aa,aa,1.-radius);
            if (wet>0.) {
                float height = max(0.,crest-inner.y);
                float2 uv=inner+.19*exitPoint.xy;
                float caustic=0.;
                for(int i=0;i<4;i++) {
                    float a=float(i);
                    float y=uv.y+.29*uv.x+.15*sin(3.*uv.x+.77*t+a*.87+yaw)
                           +.095*sin(6.*uv.x-.63*t+a)+.13*sin(1.3*t+a+front*2.);
                    caustic+=gauss(y+.32+.09*a,.021+.012*a)*.1;
                }
                float3 water=deep*.74+rim*(.19+.28*n.x+.14*sin(uv.x*5.+t*.58));
                water+=accent*(.32+.3*saturate(-uv.x)+.3*saturate(-uv.y));
                water+=ice*(caustic+.21*gauss(height,.18)+.12*gauss(d-.76,.16));
                water*=.62+.32*smoothstep(.3,.9,d)+.28*saturate(-inner.y);
                water+=ice*(.45*gauss(radius-.93,.05)+.27*gauss(radius-.83,.10))*smoothstep(.15,-.88,inner.y);
                float3 pigment=mix(float3(.06,.76,.74),float3(.45,.38,.97),purple);
                float3 daylight=mix(pigment,pearl,.29+.20*inner.y+.20*front);
                daylight+=.36*caustic+.13*gauss(height,.15);
                daylight-=.28*(1.-ink)*gauss(radius-.92,.095);
                daylight+=.12*gauss(radius-.79,.08);
                water=mix(water,daylight,day);
                float top=smoothstep(-aa,aa,inner.y-low);
                float3 surface=mix(accent,ice,.68+.23*cos(inner.x*6.+.87*t));
                surface+=.20*sin(31.*(inner.y-crest)+sin(7.*inner.x+t));
                surface=mix(surface,mix(pearl,pigment,.25+.18*cos(inner.x*7.+t)),day);
                water=mix(water,surface,top*.86);
                water=mix(water,ink,day*.65*gauss(inner.y-high,.013+aa));
                water+=.75*float3(.74,1.,1.)*gauss(inner.y-low,.009+aa);
                water+=ice*.52*gauss(inner.y-high,.009+aa);
                // Small drifting particles at different depths in the liquid.
                for(int layer=0;layer<2;layer++) {
                    float2 g=uv*(9.+layer*5.)+float2(.45*sin(t+uv.y*3.+yaw),-t*(.44+layer*.26));
                    float random=hash(floor(g));
                    float dist=length(fract(g)-.5);
                    water+=ice*smoothstep(.8,1.,random)*(.7*gauss(dist,.055)+.15*gauss(dist,.15));
                }
                color=mix(color,water,wet);
            }

            // Glass rim, internal reflection, specular lighting and contact shadow.
            color*=1.-.27*gauss(q.y+.54,.085)*smoothstep(.9,.32,abs(q.x));
            color+=sky(reflection,ice,rim)*(fresnel+.09);
            color+=ice*.34*gauss(radius-.997,.012);
            color+=.74*ice*gauss(d-.986,.011);
            color+=.39*float3(.91,.96,1.)*gauss(d-.998,.005+aa);
            color+=ice*.42*gauss(d-.878,.04)*gauss(p.x-.31,.56)*smoothstep(.34,-.84,p.y);
            float2 highlight=rotate(p,.62);
            float shine = gauss((highlight.y-.782)+.47*sq(highlight.x+.035),.051)
                          *gauss(highlight.x+.025,.32);
            color+=.8*float3(.91,.98,1.)*shine;
            color+=.64*ice*gauss(d-.941,.016)*gauss(highlight.x,.44)*smoothstep(.1,.75,p.y);
            color+=.54*gauss(d-.928,.023)*gauss(p.y-.28,.36)*smoothstep(.3,.93,p.x);
            color+=.98*pow(saturate(dot(n,normalize(light+float3(0,0,1)))),110.);
            color*=1.-.21*gauss(d,.55);
            if(day>0.) {
                color=mix(color,ink,.42*gauss(d-.966,.016));
                color=mix(color,ink,.75*smoothstep(.988,1.,d));
                color=mix(color,pearl,.30*gauss(d,.58));
            }
            pixel=mix(pixel,float4(color,1),1.-smoothstep(1.-aa,1.+aa,d));
        }

        // Intersect three concentric orbits with the camera ray and depth-test against the vessel.
        if(d>1. || orbit.z>n.z) {
            float w=aa*sqrt(sq(cos(angle))+sq(sin(angle)/sin(tilt)));
            float lobe=pow(.5+.5*cos(angle*2.-t*.44-yaw),5.);
            float ring=gauss(ringRadius-1.39,.008+w)+.42*gauss(ringRadius-1.28,.004+w)
                     +.44*gauss(ringRadius-1.54,.004+w);
            float band=smoothstep(1.30,1.32,ringRadius)*smoothstep(1.46,1.44,ringRadius);
            float tick=smoothstep(.82,1.,cos(96.*(angle-yaw*.25)))*gauss(ringRadius-1.492,.028);
            float lightness=.38+.46*lobe+.08*sin(6.*angle+.5*t);
            float strength=saturate(ring*(.80+.24*lobe)+.5*tick+band*(.085+.11*lobe));
            float3 rail=mix(mix(rim,ice,lightness),float3(1.),.14+.40*lobe);
            rail=mix(rail,accent*.58,day*.83);
            pixel=mix(pixel,float4(rail,1.),strength);
            pixel.rgb+=.15*(1.-day)*ice*gauss(ringRadius-1.39,.04)*lobe;
        }

        for(int i=0;i<3;i++) {
            float a=t*(.43+.06*i)+yaw+float(i)*2.094+.50;
            float r=i==0?1.39:(i==1?1.28:1.54);
            float2 center=rotate(float2(r*cos(a),-r*sin(a)*sin(tilt)),roll);
            float z=r*sin(a)*cos(tilt);
            float radius=i==0?.06:(i==1?.034:.022);
            float2 dp=p-center;
            if(d<1. && z<n.z) continue;
            float len=length(dp);
            float3 bn=float3(dp/radius,sqrt(saturate(1.-sq(len/radius))));
            float3 metal=bubble(bn,light,i==0?float3(1.,.84,.61):ice);
            float aura=gauss(len,radius*2.3)*.33;
            pixel=mix(pixel,float4(metal,1.),aura);
            pixel=mix(pixel,float4(metal,1.),1.-smoothstep(radius-aa,radius+aa,len));
        }
        return saturate(pixel);
    }
    """
}
