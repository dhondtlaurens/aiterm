// The last shot. Trace the two windows, the smoked pane and the two cast
// pieces of the prompt. Coordinates are the icon artist's units before the
// isometric projection. In an object's coordinates the front is at z=0.
struct Ray {
    float3 origin, direction;
};
struct Hit {
    float3 point, normal;
    float coverage;
};
struct Cut {
    float2 size;
    float radius, depth, bevel;
    bool chevron;
};

float4 over(float4 front, float4 back) {
    return front + (1.f - front.a) * back;
}

// Two signed half-planes blended like this meet along a quadratic arc.
// Its tangents sit at the two inset points used in the icon drawing.
float joinFaces(float a, float b, float span) {
    float h = saturate(.5f + .5f*(a-b)/span);
    return mix(b,a,h) + span*h*(1.f-h);
}

// From the icon artist's vee([-33,80],[-6,58],[-33,30],20,13), grown
// 1.04x about (0,47). The lower arm is intentionally a little narrower.
float chevron(float2 p) {
    constexpr float2 a = float2(.63167295f,.77523499f);
    constexpr float2 b = float2(.71984430f,-.69413557f);
    float upper = dot(p,a)-51.763093f;
    float lower = dot(p,b)+38.297111f;
    float head = dot(p,float2(-a.y,a.x))-77.973709f;
    float tail = dot(p,float2(b.y,-b.x))-2.716898f;
    float first = joinFaces(max(upper,-upper-20.8f),head,5.f);
    float second = joinFaces(max(lower,-lower-13.52f),tail,5.f);
    float inner = -joinFaces(-first,-second,2.990f);
    return max(inner,joinFaces(upper,lower,6.976f));
}

float cutFace(float2 p, Cut c) {
    return c.chevron ? chevron(p + float2(-17,56)) : sdBox(p, c.size, c.radius);
}

float crystalDistance(float3 p, Cut c) {
    float2 edge = float2(cutFace(p.xy, c), abs(p.z + c.depth*.5f)-c.depth*.5f) + c.bevel;
    return min(max(edge.x,edge.y),0.f) + length(max(edge,0.f)) - c.bevel;
}

// Bound each extrusion tightly before marching. Keep the closest approach
// to the silhouette so a glancing ray can make partial pixel coverage.
Hit traceCut(Ray ray, Cut c, float aa) {
    float3 ext = float3(c.size, c.depth*.5f);
    float3 p = ray.origin + float3(0,0,ext.z);
    float3 d = ray.direction;
    float3 inv = 1.f / select(d, float3(1.e-6f), abs(d) < 1.e-6f);
    float3 mid = -p * inv, span = (ext + aa) * abs(inv);
    float3 lo = mid - span, hi = mid + span;
    float start = max(0.f, max(lo.x,max(lo.y,lo.z)));
    float end = min(hi.x,min(hi.y,hi.z));
    if (end < start) return {};
    float near = aa, at = start;
    float t = start;
    for (int i=0; i<28; i++) {
        if (t > end) break;
        float h = crystalDistance(ray.origin + t*d, c);
        if (h < near) { near = h; at = t; }
        if (h < .003f) break;
        t += h;
    }
    if (near >= aa) return {};
    float3 q = ray.origin + at*d;
    float2 delta = float2(.019f,0);
    float3 n = float3(crystalDistance(q + delta.xyy,c) - crystalDistance(q - delta.xyy,c),
                      crystalDistance(q + delta.yxy,c) - crystalDistance(q - delta.yxy,c),
                      crystalDistance(q + delta.yyx,c) - crystalDistance(q - delta.yyx,c));
    return { q, normalize(n), 1.f - smoothstep(.003f, aa, near) };
}

// Three long softboxes over the scene. The brightest one sweeps from the
// short edge of the smoked glass across the machined face of the chevron.
float3 room(float3 normal, float3 eye, float3 pos, float time) {
    float3 r = reflect(-eye,normal);
    r.xy = turn(r.xy, .32f*sin(time*1.1f));
    float sweep = smoothstep(.85f,3.98f,time);
    float edge = dot(pos, float3(.0051f,.002f,-.0048f));
    float f = dot(r, float3(.72f,-.18f,.76f)) + edge - .36f + .78f*sweep;
    float back = max(0.f,-r.y);
    float key = (.81f*bell(f,.169f) + .6f*bell(f+.16f,.028f)) * (.6f + .4f*back);
    float rim = .74f*bell(r.z + .2f*r.x - .36f,.076f) * (.51f + .49f*cos(r.y*4.f));
    float rod = bell(r.x + .21f*r.z + .04f*edge + .72f, .046f);
    float square = saturate(.5f + .5f*r.z);
    float grid = .087f * square + .074f * bell(r.y,.55f);
    return float3(1,.987f,.956f)*key + float3(.81f,.89f,1.f)*(rim + rod*.9f) + grid;
}

// Shape a specular shoulder before the eight-bit target. Neutral whites
// and the little emissive cursor retain their surface detail under the key.
float3 shoulder(float3 x, float start) {
    float knee = 1.f-start;
    return min(x,start) + knee*(1.f-exp(-max(x-start,0.f)/knee));
}

float3 material(Hit hit, float3 eye, float3 normal, float3 position, float3 tint,
                int id, float t, float df, float glow) {
    float3 ref = room(normal,eye,position,t);
    float grazing = pow(saturate(1.f-abs(dot(normal,eye))), 3.f);
    float thickness = 1.f - smoothstep(.2f,.96f, hit.normal.z);
    float high = saturate(.5f*normal.z - .39f*normal.x + .37f);
    float gloss = .42f + .58f*smoothstep(-.8f,.3f,normal.z);
    float polish = bell(df+1.12f,.58f) * (.21f+.79f*high) * gloss;
    float edge = .38f * grazing + .5f * polish;
    float3 light = float3(.91f,.949f,1.f);
    if (id == 1) {
        float3 front = float3(.23f,.245f,.286f) + .081f * high;
        float lip = bell(hit.point.z+2.6f,.68f) + .8f*bell(hit.point.z+15.f,1.f);
        float wash = bell(position.x*.83f+position.y*.59f-24.f*cos(t*.85f),42.f);
        float3 side = light*(.067f+.36f*high+.082f*lip+.092f*wash);
        float3 ink = mix(front,side,thickness) + edge*light;
        float3 nearCursor = position - float3(39,20,19);
        ink += tint * glow * .118f * bell(length(nearCursor),24.f);
        return shoulder(ink + ref * (.3f + .47f*thickness),.49f);
    }
    if (id == 2) {
        float3 porcelain = mix(tint*(.82f + .1f*high), light*(.34f+.44f*high),thickness);
        return shoulder(porcelain + (.17f+.56f*thickness)*ref + edge*.63f,.78f);
    }
    // Light enters the cursor at the centre, gathers just inside the
    // polished lip and leaves a second, fainter edge at the mounting face.
    float3 p = hit.point;
    float back = bell(p.z+7.13f,.61f);
    float shoulderLight = bell(df+1.88f,1.48f) * (.58f+.42f*high);
    float fire = glow*(1.f + .34f*bell(t-2.31f,.18f));
    float face = .91f + .1f*high + .12f*saturate(.51f-.063f*p.y);
    float3 body = mix(.21f*light, tint*face, glow) * (1.f-.52f*thickness);
    float3 brilliant = mix(light, mix(tint,1.f,.58f), glow);
    float3 internal = room(-normal, refract(-eye,normal,.675f),position,t);
    float band = p.y + .49f*p.x - 29.f + smoothstep(1.46f,3.98f,t)*49.f;
    float glint = .24f*bell(band,5.4f) + .09f*bell(band+4.4f,.51f);
    float3 lightPipe = tint * fire * (.24f*shoulderLight + .26f*thickness*high);
    float3 lip = light * (1.21f*edge + .46f*back + .09f*glow*shoulderLight);
    float3 specular = brilliant * (ref*(.19f+.59f*thickness) + glint + .18f*internal);
    return shoulder(body + lightPipe + lip + specular,.81f);
}

struct Bench {
    float3 eye, right, down;
    float2 centre;
    float scale, gap;
    float assembly, polish, stand, logo, time, expand, light, dock;
    float3 prompt, paper, base, muted;
    float4 frame;
    float pixelWidth;
};

// Both glyphs are independent solids on the pane. Rotate the hinge, the
// surface normals, the lit edge and its reflection through the same angle.
float4 prompt(Ray ray, Bench s, float aa, thread float2 &shift) {
    shift = 0;
    if (s.logo <= 0) return float4(0);
    float theta = s.stand * M_PI_F * .5f;
    float3 up = float3(0,-cos(theta),sin(theta));
    float3 front = float3(0,sin(theta),cos(theta));
    float3x3 world = float3x3(float3(1,0,0), up, front);
    float3x3 local = transpose(world);
    float3 hinge = float3(-.39f, -13.77f + 61.64f*cos(theta), .01f);
    float k = 1.34f;
    Ray pane = { local * (ray.origin - hinge) / k, local * ray.direction };
    // The tablet extrudes from the lid first. The inlays arrive a fraction
    // of a beat later, while their contact faces stay on the glass.
    float slab = smoothstep(0.f,.85f,s.logo);
    float4 mark = 0;
    for (int i = 1; i<=3; i++) {
        float rise = i == 1 ? slab : smoothstep(i == 2 ? .14f : .28f, 1.f, s.logo);
        if (rise < .003f) continue;
        float width = mix(17.2f,38.48f,s.expand);
        Cut cut = i == 1 ? Cut{float2(56,46),19.f,17.f,2.1f,false}
                : i == 2 ? Cut{float2(24,33),1.f,8.f,1.35f,true}
                         : Cut{float2(width*.5f,7.8f),7.8f,8.f,1.34f,false};
        cut.depth *= rise;
        cut.bevel = min(cut.bevel, .46f*cut.depth);
        float frontDepth = 17.f * slab + 9.f * rise;
        float3 centre = i == 1 ? float3(0,46,17.f * slab)
                      : i == 2 ? float3(-17,56,frontDepth)
                               : float3(5.2f+width*.5f,22.56f,frontDepth);
        Ray cast = {pane.origin - centre, pane.direction};
        Hit hit = traceCut(cast, cut, aa/k);
        if (hit.coverage <= 0) continue;
        float3 n = world * hit.normal;
        float3 position = hinge + k * (world * (hit.point + centre));
        float df = cutFace(hit.point.xy,cut);
        float3 ink = material(hit, -ray.direction, n, position, i==2 ? s.paper : s.prompt,
                              i, s.time, df, s.light);
        float opacity = 1.f;
        if (i == 1) {
            // Refract the view ray through the depth of the pane. Parallel
            // faces give the exit ray the original direction but shift its
            // image. At a cut edge the polished back wall catches the light.
            float3 glass = refract(ray.direction,n,1.f/1.48f);
            float path = (hit.point.z + cut.depth)/max(-dot(glass,front),.42f);
            float3 offset = path*glass;
            float2 exit = hit.point.xy + (local*offset).xy;
            float rear = sdBox(exit,cut.size,cut.radius);
            float flat = saturate(hit.normal.z);
            float transmission = (1.f-smoothstep(-1.f,1.f,rear))*flat;
            shift = float2(dot(offset,s.right),dot(offset,s.down)) * k*s.scale*hit.coverage*transmission;
            opacity = 1.f - (.29f*transmission + .12f*flat);
            ink += s.paper * (.32f*bell(rear, max(.56f,aa)) + .07f*bell(rear,3.8f))*flat;
            float2 p = hit.point.xy + float2(0,46);
            float2 cursor = float2(5.2f+width*.5f,22.56f);
            float bar = sdBox(p-cursor,float2(width*.5f,7.8f),7.8f);
            float key = chevron(p);
            float fall = chevron(p - float2(3.61f,-4.62f));
            float occlusion = .45f*bell(max(0.f,key),2.f) + .34f*bell(max(0.f,fall),4.5f);
            occlusion += (.68f-.45f*s.light)*bell(max(0.f,bar),3.f);
            ink *= 1.f - min(.91f,occlusion)*s.logo;
            float hot = bell(p.x-cursor.x,width*.76f) * bell(p.y-17.f,14.f);
            float streak = p.x - cursor.x + .072f*p.y + .011f*(p.y-22.f)*(p.y-22.f);
            float focus = .19f*bell(bar,14.7f) + .32f*bell(bar,3.8f) + .14f*hot;
            focus += (.21f*bell(streak-11.f,6.f)+.08f*bell(streak-16.f,1.8f))*bell(p.y-7.f,13.f);
            ink += s.prompt * s.light * focus;
            float stripe = p.x - p.y*.51f + 84.f - 112.f*smoothstep(1.7f,4.52f,s.time);
            float card = smoothstep(-34.f,-33.5f,stripe)*(1.f-smoothstep(10.f,10.6f,stripe));
            ink += .143f*card*(1.f-smoothstep(10.f,35.f,abs(stripe)))*saturate(hit.normal.z);
            ink += .046f*bell(stripe-13.f,1.3f);
            ink *= .63f+.37f*smoothstep(-3.f,23.f,p.y);
            // The hard launch lighting gives way to the soft shading of
            // the app icon as the camera lands.
            ink = mix(ink, .88f*ink + flat*(.14f+bell(df+1.6f,1.2f)*.35f),s.dock);
            opacity += s.dock*(1.f-opacity)*.35f;
        }
        mark = over(float4(ink,1.f)*hit.coverage*opacity*smoothstep(0.f,.23f,rise), mark);
    }
    return mark;
}

float4 sheet(float2 xy, Bench s, bool top, float4 window, texture2d<float> desk, float aa) {
    float2 centre = mix(window.xy, s.centre, s.assembly);
    if (!top) centre.y += s.assembly*s.scale*s.gap*abs(s.down.z);
    float2 p = (xy - centre) / s.scale;
    float2 ext = mix(window.zw*.5f/s.scale,float2(92.5f),s.polish);
    float pixel = s.frame.w / s.scale;
    float radius = mix(s.frame.x * pixel, 12.f, s.polish);
    float depth = mix(.31f,10.f,s.assembly);
    Cut surface = {ext, radius, depth, min(depth*.5f,1.45f),false};
    float3 base = s.right*p.x + s.down*p.y;
    Ray ray = { base + s.eye * 360.f, -s.eye };
    Hit hit = traceCut(ray,surface,aa);
    // Project the shadow with the window. Keep its original offset and
    // penumbra at lift-off so even the first few frames match the desktop.
    float shade = 0.f;
    if (s.polish < 1.f) {
        float2 local = base.xy - s.eye.xy * base.z / s.eye.z;
        float blur = (top ? s.frame.z : s.frame.y) * pixel;
        float d = sdBox(local,ext,radius);
        float dist = sdBox(local - float2(0,blur*.55f),ext,radius + blur*.35f);
        shade = (.44f*bell(max(0.f,dist),blur) + .29f*bell(max(0.f,d),.31f*blur)) * (1.f-s.polish);
    }
    float4 shadow = float4(0,0,0,shade);
    if (hit.coverage <= 0) return shadow;
    float3 normal = hit.normal;
    float3 q = hit.point;
    float wall = 1.f-smoothstep(.15f,.96f,normal.z);
    float along = .5f + .5f*q.y / ext.y;
    float upper = saturate(.71f - .54f*normal.x - .1f*normal.y);
    float3 ref = room(normal,s.eye,q,s.time);
    float df = cutFace(q.xy,surface);
    float rim = bell(df+1.12f, max(.73f,aa));
    float3 face = mix(s.base,s.muted,.13f+.09f*(1.f-along));
    float sheen = dot(q.xy,float2(.52f,-.79f)) + 37.f*sin(s.time*1.6f);
    float bands = .11f*bell(sheen-10.f,18.f) + .057f*bell(sheen+11.f,3.1f);
    float3 side = s.paper*(.049f+.21f*upper + bands) + ref*.76f;
    float3 ink = mix(face + ref*.12f,side,wall);
    ink += s.paper * (rim*.49f + .25f*bell(q.z+depth-.46f, max(.41f,aa)));
    if (top) {
        float2 grid = q.xy - 0.5f;
        float etch = bell(sdBox(grid, float2(78.5f),8.f),max(.44f,aa));
        float dash = smoothstep(-.4f,.4f,sin(M_PI_F*.2f*(abs(grid.x)-abs(grid.y))));
        ink += etch * dash * .35f;
        // The soft shadow follows the glass all the way up on its hinge.
        float angle = s.stand*M_PI_F*.5f;
        float inset = 11.39f*sin(angle);
        float span = inset + 61.64f*cos(angle);
        float contact = sdBox(q.xy - float2(-.39f,inset-13.77f),float2(73.7f,span),min(span,18.f));
        float shade = bell(max(0.f,contact),7.f);
        float diffusion = bell(max(0.f,contact),26.f);
        ink *= 1.f - (.46f*shade+.39f*diffusion)*s.logo;
        float2 landed = mix(float2(39,2),float2(45,-34),s.dock);
        float2 ellipse = q.xy - landed;
        float spill = bell(length(ellipse * float2(.58f,1)),28.f);
        float pool = .11f*bell(ellipse.x - .009f*ellipse.y*ellipse.y,7.f)*bell(ellipse.y,51.f);
        ink += s.prompt * ((.39f*spill+pool)*s.light);
        if (s.logo > 0 && wall<1.f) {
            float3 mirror = reflect(-s.eye,float3(0,0,1));
            float2 ignored;
            float4 reflection = prompt(Ray{q,mirror},s,aa*2.7f,ignored);
            float reflectivity = .23f * (1.f - wall) * (.16f+.84f*bell(q.y,52.f)) * s.stand*(1.f-s.dock);
            ink = over(reflection*reflectivity,float4(ink,1)).rgb;
        }
    } else {
        float shade = sdBox(q.xy - float2(8,12),float2(88),12.f);
        ink *= 1.f - .32f*s.assembly*bell(max(shade,0.f),21.f)*(1.f-wall);
    }
    float4 result = float4(shoulder(ink,.68f),1.f) * (top ? .96f : .76f);
    if (s.polish < 1) {
        constexpr sampler samp(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear, max_anisotropy(4));
        float2 uv = (window.xy + q.xy/ext*window.zw*.5f) / float2(1920,1080);
        // The neighbouring ray can miss at the silhouette. Use the exact
        // footprint on the face so mip selection never depends on that ray.
        // Match the flat capture on the first frame, then soften a little
        // down the long axis as the two windows tilt away from the viewer.
        float filterWidth = mix(exp2(-imageDetail),.58f,smoothstep(0.f,.18f,s.assembly));
        float2 unit = window.zw*(.5f*s.pixelWidth*filterWidth) / (ext*float2(1920,1080));
        float2 vertical = s.down.xy - s.eye.xy * (s.down.z/s.eye.z);
        float4 original = desk.sample(samp, uv, gradient2d(s.right.xy*unit, vertical*unit));
        result = mix(original, result, mix(s.polish,1.f,wall*smoothstep(0.f,.14f,s.assembly)));
    }
    return over(result * hit.coverage,shadow);
}

fragment float4 crystal(Vertex f [[stage_in]], constant Layer& l [[buffer(0)]], texture2d<float> art [[texture(0)]],
                        constant float4* spec [[buffer(1)]]) {
    float4 r = spec[0], k = spec[1], pose = spec[2], action = spec[3];
    float3 v = float3(r.y,r.x,0);
    float3 z = float3(0,0,1);
    Bench s = { v*r.z + z*r.w, float3(r.x,-r.y,0), v*r.w - z*r.z, k.xy, k.z, k.w,
        pose.x, pose.y, pose.z, pose.w, action.x, action.y, action.z, action.w,
        spec[6].rgb, spec[7].rgb, spec[8].rgb, spec[9].rgb, spec[10], 1920.f / l.fx.w / k.z };
    float2 xy = f.local;
    float aa = max(.035f, .71f * s.pixelWidth);
    float2 p = (xy - s.centre) / s.scale;
    Ray ray = {s.right*p.x + s.down*p.y + s.eye*360.f,-s.eye};
    float2 shift;
    float4 mark = prompt(ray,s,aa,shift);
    float4 below = sheet(xy+shift,s,false,spec[4],art,aa);
    float4 above = sheet(xy+shift,s,true,spec[5],art,aa);
    return over(mark,over(above,below))*l.style.w;
}
