// Turn the app's animated outlines into a pair of distance fields for each
// pane. The outline includes straight sections and disjoint closed curves.
float contour(float2 p, device const float4* paths, uint start, uint end) {
    float nearest = 16384.f;
    int winding = 0;
    for (uint j = start; j < end; j++) {
        float4 edge = paths[j];
        float2 v = p - edge.xy, d = edge.zw;
        float2 offset = v - d * saturate(dot(v,d)/max(1.e-10f, dot(d,d)));
        nearest = min(nearest, dot(offset,offset));
        if ((v.y >= 0) != (v.y >= d.y)) {
            if ((wedge(d,v) > 0) == (d.y > 0)) winding += d.y > 0 ? 1 : -1;
        }
    }
    return sqrt(nearest) * (winding == 0 ? 1.f : -1.f);
}

kernel void grind(texture2d_array<float, access::write> field [[texture(0)]],
                  constant float4* index [[buffer(0)]], device const float4* paths [[buffer(1)]],
                  uint3 threadID [[thread_position_in_grid]]) {
    float4 rect = index[2 * threadID.z];
    uint3 cuts = uint3(index[2 * threadID.z + 1].xyz);
    float2 uv = (float2(threadID.xy) + .5f) / float2(field.get_width(), field.get_height());
    float2 p = rect.xy + rect.zw * uv;
    float rim = contour(p, paths, cuts.x, cuts.y);
    float ink = contour(p, paths, cuts.y, cuts.z);
    field.write(float4(rim,ink,0,0),threadID.xy, threadID.z);
}

struct CastStack {
    float4 axes, foot, wires, spot, pigment, above, strength, lens, edge, sheet[3], wall[4];
};
struct CastPane {
    float4 bounds, hinge, depth, logo, glow, ink, top, side, bevel, shine, back;
    float4 face[3], rim[3];
};
struct CastView {
    float3 right, down, eye;
    float3 lamp;
    float aa, time, power, active, opacity;
    float4 spot, pigment;
};
struct Stamp {
    float3 origin;
    float3x3 local;
    float thickness;
};

Stamp stamp(constant CastPane& pane) {
    float2 back = pane.depth.xy;
    float thickness = length(back);
    float2 front = -back / thickness;
    float2 up = pane.hinge.zw;
    // Invert the exact hinge transform, including the spring's stretch.
    float det = wedge(up,front);
    float3x3 local = float3x3(float3(1,0,0), float3(0,front.y,-up.y)/det, float3(0,-front.x,up.x)/det);
    return { float3(0,pane.hinge.xy), local, thickness };
}

float2 fieldAt(float2 q, float4 bounds, uint i, texture2d_array<float> field) {
    constexpr sampler samp(coord::normalized, address::clamp_to_edge, filter::linear);
    return field.sample(samp,(q-bounds.xy)/bounds.zw,i,level(0)).xy;
}

Hit traceStamp(Ray ray, Stamp s, float4 bounds, uint i, texture2d_array<float> field, float aa) {
    float3 p = s.local * (ray.origin - s.origin);
    float3 d = s.local * ray.direction;
    float3 inv = 1.f / select(d, float3(1.e-6f), abs(d)<1.e-6f);
    float3 a = (float3(bounds.xy,-s.thickness)-aa-p)*inv;
    float3 b = (float3(bounds.xy+bounds.zw,0)+aa-p)*inv;
    float3 lo = min(a,b), hi = max(a,b);
    float t = max(0.f,max(lo.x,max(lo.y,lo.z)));
    float end = min(hi.x,min(hi.y,hi.z));
    if (t >= end) return {};
    float bevel = min(s.thickness*.24f,1.66f);
    float closest = aa;
    float3 hit = p;
    for (int j=0; j<32; j++) {
        if (t > end) break;
        float3 q = p + t*d;
        float face = fieldAt(q.xy,bounds,i,field).x;
        float2 edge = float2(face,abs(q.z+s.thickness*.5f)-s.thickness*.5f) + bevel;
        float dist = min(max(edge.x,edge.y),0.f) + length(max(edge,0.f)) - bevel;
        if (dist < closest) {
            closest = dist;
            hit = q;
        }
        if (closest < .003f) break;
        t += dist;
    }
    if (closest >= aa) return {};
    float face = fieldAt(hit.xy,bounds,i,field).x;
    float z = hit.z+s.thickness*.5f;
    float2 blend = max(0.f,float2(face,abs(z)-s.thickness*.5f)+bevel);
    float3 n = float3(0,0,sign(z));
    if (blend.x > 0) {
        float2 e = float2(1.48f,0);
        float2 delta = float2(
            fieldAt(hit.xy + e.xy,bounds,i,field).x - fieldAt(hit.xy - e.xy,bounds,i,field).x,
            fieldAt(hit.xy + e.yx,bounds,i,field).x - fieldAt(hit.xy - e.yx,bounds,i,field).x);
        delta /= max(length(delta),.001f);
        n = float3(delta * blend.x, sign(z) * blend.y);
    }
    return { hit, n / max(.001f,length(n)), 1.f-smoothstep(.003f,aa,closest) };
}

float4 gradient3(constant float4* colors, float middle, float t) {
    return t < middle ? mix(colors[0],colors[1],t/middle)
                      : mix(colors[1],colors[2],(t-middle)/(1.f-middle));
}

// Broad light through the far edge and two travelling strips of specular
// light. The reflections depend on both surface normal and room position.
float3 softboxes(float3 n, float3 eye, float3 q, float time) {
    float3 r = reflect(-eye,n);
    float sweep = .5f + .5f * sin(time * 1.07f);
    float ridge = dot(q,float3(.006f,-.004f,.003f)) - .8f + 1.72f*sweep;
    r.xy = turn(r.xy,.22f*cos(time*.85f));
    float high = bell(r.z-.58f*r.x-.46f+.28f*ridge,.31f);
    float key = bell(r.x + .55f*r.y + .2f*r.z + .45f + ridge,.082f);
    float strip = r.y + r.z*.27f - .016f + ridge*.24f;
    float soft = bell(strip,.194f) + .54f*bell(strip+.237f,.039f);
    float rim = bell(r.x-.59f*r.z-.47f,.045f);
    return float3(.84f,.92f,1.f) * (.77f*high + .91f*rim) + float3(1,.965f,.915f) * (.71f*soft+.92f*key);
}

// Render a pane in its own coordinates. Face, lip, side, ink and logo are
// the same material stops and artwork as the mark at its native UI size.
float4 vitreous(Hit hit, Stamp s, float3 eye, CastView v, constant CastPane& m, uint i,
                 texture2d_array<float> field, texture2d<float> logo, bool mirror) {
    float3 q = hit.point;
    float2 uv = (q.xy - m.bounds.xy) / m.bounds.zw;
    float2 distances = fieldAt(q.xy,m.bounds,i,field);
    float t = saturate(dot(uv,float2(.38f,.62f)));
    float4 face = gradient3(m.face,m.depth.w,t);
    float4 rim = gradient3(m.rim,.5f,t);
    float3 n = normalize(transpose(s.local) * hit.normal);
    float3 position = s.origin + float3(q.x, m.hinge.zw*q.y - normalize(m.depth.xy)*q.z);
    float3 lit = softboxes(n,eye,position,v.time);
    float facing = saturate(hit.normal.z);
    float wall = 1.f - smoothstep(.16f,.98f,facing);
    float sky = saturate(.53f + .46f*n.z - .28f*n.x);
    float high = saturate(.45f + .64f*n.z - .24f*n.x);
    float grazing = pow(1.f-saturate(dot(n,eye)),3.f);
    float bevel = bell(distances.x+1.53f,1.48f);
    float glow = bell(distances.x+1.69f,.5f);
    float3 side = mix(m.side.rgb,m.top.rgb,sky*sky) * (.5f+.31f*sky);
    float depth = -q.z/s.thickness;
    side *= .65f + .26f * cos(depth*7.8f) + .18f*bell(depth-.76f,.056f);
    side += rim.rgb * (.51f*bell(depth-.90f,.066f) + .24f*bell(depth-.75f,.07f));
    side += lit * (.39f+.32f*high) + rim.rgb * grazing*.32f;
    side += m.glow.rgb * (.09f + .09f*bell(depth-.35f,.08f));
    side += mix(m.top.rgb, m.glow.rgb, .24f) * (.43f * bell(depth-.08f,.071f));
    float3 glass = face.rgb * (.81f+.17f*sky);
    glass = mix(glass,m.back.rgb,m.back.a*.12f);
    glass *= .78f + .22f*smoothstep(-4.f,28.f,q.y);
    float band = -78.f + 95.f*m.depth.z;
    float stripe = q.x - .49f*q.y - band + 41.f + sin(v.time*1.14f)*16.f;
    float reflection = 1.f - smoothstep(25.2f,26.8f,abs(stripe));
    glass += m.shine.rgb * m.shine.a * (reflection*.59f + .32f*bell(stripe+30.f,1.f));
    glass += lit * .104f;
    glass = mix(glass,m.bevel.rgb, bevel *.82f*m.bevel.a);
    glass += rim.rgb * (glow * (.35f+.42f*high) + grazing*.38f + .18f*bell(distances.x,4.76f));
    float opacity = face.a + (1.f-face.a) * (.32f + .68f*bevel);
    if (facing > 0) {
        // The back rim seen through the front face. A ray that misses the
        // back of the casting reflects inside a wall and leaves a dark band.
        float3 transmitted = s.local * refract(-eye,n,1.f/1.49f);
        float2 offset = transmitted.xy * ((s.thickness + q.z) / max(.32f,-transmitted.z));
        float2 rear = q.xy + offset;
        float2 interior = clamp(rear,m.bounds.xy,m.bounds.xy+m.bounds.zw);
        float sd = fieldAt(interior,m.bounds,i,field).x + length(rear-interior);
        float density = saturate(.19f+3.1f*(1.f-m.face[0].a));
        float line = bell(sd+.77f,max(.61f,v.aa));
        float wall = smoothstep(-1.3f,1.3f,sd);
        float3 internal = softboxes(-n,transmitted,position,v.time);
        float3 rimLight = mix(rim.rgb,m.top.rgb,.43f);
        float depth = facing * density;
        glass *= 1.f - depth * (.33f*wall + .11f*bell(sd-1.42f,1.2f));
        glass += depth * (rimLight*(.32f*line + .096f*bell(sd,2.4f)) + internal*wall*.22f);
        opacity += (1.f-opacity) * depth * wall * .57f;
    }
    if (m.logo.z > 0) {
        constexpr sampler sampleLogo(coord::normalized, address::clamp_to_zero, filter::linear, mip_filter::linear);
        float2 delta = q.xy - m.logo.xy;
        float2 location = delta / float2(m.logo.z,-m.logo.z) + .5f;
        float levelOfDetail = max(0.f,log2(v.aa*float(logo.get_width())/m.logo.z));
        float4 mark = logo.sample(sampleLogo,location,level(levelOfDetail + (mirror ? 2.f : 0.f)));
        float bloom = bell(length(delta),38.f);
        glass += m.glow.rgb * (.189f * bloom + .063f * bell(length(delta),58.f));
        float4 shadow = logo.sample(sampleLogo,location+float2(-.016f,-.027f),level(4.f));
        glass *= 1.f - .36f*shadow.a;
        float line = bell(stripe-4.f,3.8f)*.23f;
        glass = glass * (1.f-mark.a) + mark.rgb * (1.03f+line);
    }
    if (m.ink.a > 0) {
        float aa = max(.16f,v.aa);
        float stroke = 1.f - smoothstep(-aa,aa,distances.y);
        float light = bell(distances.y-.59f,max(.61f,aa));
        glass = mix(glass,m.ink.rgb,m.ink.a*stroke);
        glass += rim.rgb * .33f*light;
        glass *= 1.f-.26f*bell(distances.y+1.16f,1.34f);
    }
    glass = mix(glass,side,wall);
    if (v.power > 0) {
        float beam = (.21f + .78f*bell(uv.y-.22f-.57f*uv.x,.19f)) * v.power;
        float3 edge = v.lamp * (.61f*wall + .44f*bevel + .13f*glow);
        glass += beam * edge;
        glass = mix(glass, glass * mix(1.f, v.lamp, .46f), beam);
        if (m.ink.a > 0) {
            float stroke = 1.f - smoothstep(-1.1f, 1.2f, distances.y);
            float3 direct = v.lamp * (.45f * stroke + .21f * bell(distances.y, 3.7f));
            glass += v.power * direct * (1.f-wall);
        }
    }
    glass += rim.rgb * rim.a * (.21f+.36f*high) * bell(facing-.6f,.39f) * bevel;
    if (v.spot.w > 0) {
        float distance = length(v.spot.xyz - position) / v.spot.w;
        float focused = v.pigment.w * bell(distance,.65f);
        float glow = v.pigment.w * bell(distance,1.46f);
        float3 lamp = v.pigment.rgb * v.pigment.rgb;
        glass *= mix(float3(1),lamp,.78f*focused+.17f*glow);
        glass += lamp * ((.094f + .22f*wall) * glow + .39f*focused);
        glass += .23f * v.pigment.w * bell(distance,.18f);
        glass += .34f * lit * glow * bevel;
    }
    opacity = mix(opacity,.98f,wall);
    return float4(shoulder(glass,.78f),1.f) * hit.coverage * opacity;
}

// A soft key to camera left. Trace the silhouettes between it and a
// surface, broadening the penumbra as the caster gets further away.
float occlusion(float3 position, Stamp s, float4 bounds, uint i, texture2d_array<float> field) {
    float3 q = s.local*(position - s.origin);
    float3 light = s.local*float3(-.72f,.55f,1);
    float t = (clamp(q.z,-s.thickness,0.f)-q.z) / max(.01f,light.z);
    if (t < 0.f || t >= 116.f) return 0.f;
    float2 p = q.xy + t*light.xy;
    float2 inside = clamp(p,bounds.xy,bounds.xy+bounds.zw);
    float dist = fieldAt(inside,bounds,i,field).x + length(p-inside);
    float blur = 2.8f + t*.25f;
    return (1.f - smoothstep(-blur,blur,dist)) * exp2(-t*.015f);
}

float4 inscription(Ray ray, CastView view, constant CastStack& stack, constant CastPane* panes,
                  texture2d_array<float> field, texture2d<float> logo, bool mirror) {
    float scale = stack.foot.z;
    ray.origin = (ray.origin - float3(stack.foot.xy,0)) / scale;
    float4 ink = 0;
    for (uint i=0; i < uint(stack.foot.w); i++) {
        constant CastPane& m = panes[i];
        Stamp s = stamp(m);
        Hit hit = traceStamp(ray,s,m.bounds,i,field,view.aa/scale);
        if (hit.coverage > 0) {
            float4 sample = vitreous(hit,s,-ray.direction,view,m,i,field,logo,mirror);
            if (!mirror && i+1 < uint(stack.foot.w)) {
                float3 pos = s.origin + float3(hit.point.x, m.hinge.zw*hit.point.y - normalize(m.depth.xy)*hit.point.z);
                float shade = 0;
                for (uint j=i+1; j < uint(stack.foot.w); j++) {
                    shade = max(shade,occlusion(pos,stamp(panes[j]),panes[j].bounds,j,field));
                }
                sample.rgb *= 1.f - .39f*shade;
            }
            ink = over(sample,ink);
        }
    }
    return ink * view.opacity;
}

// The four tracks are the paths from GlassMark.drawLines, parameterised
// by distance so their heads keep a constant speed through the elbows.
float3 traces(float2 xy, float4 progress, float aa, CastView v) {
    constexpr float4 runs[4] = { {-36,26,-62,66}, {-12,20,-24,76}, {12,26,24,70}, {36,20,58,60} };
    float3 light = 0;
    for (int j=0;j<4;j++) {
        float way = progress[j];
        if (way < .001f) continue;
        float4 r = runs[j];
        float offset = abs(r.z-r.x);
        float along = (r.w-14.f + .414213562f*offset) * way;
        float signal = 2.5f * (v.spot.x - r.x);
        float reach = signal;
        float2 a = float2(r.x,14);
        float2 pulse = a;
        float2 corners[] = {float2(r.x,r.y), float2(r.z,r.y+offset), float2(r.z,r.w)};
        float dist = 1e5f;
        for (int k=0;k<3;k++) {
            float2 d = corners[k]-a;
            float size = length(d);
            float2 direction = d / size;
            float2 p = xy-a;
            float cover = min(size,along);
            dist = min(dist,length(p - direction * clamp(dot(direction,p),0.f,cover)));
            pulse += direction * clamp(reach,0.f,cover);
            reach -= cover;
            a += direction * cover;
            along -= size;
            if (along <= 0) break;
        }
        float trail = 1.f - smoothstep(1.3f-aa,1.3f+aa,dist);
        float dot = 1.f - smoothstep(5.f*way-aa,5.f*way+aa,length(xy-a));
        float line = saturate(4.f*way) * (max(dot,trail) + .17f * bell(dist,4.2f) + .16f*bell(length(xy-a),7.3f));
        // Each trace picks up the light as it crosses that connection.
        float latch = .61f + .39f*bell(max(0.f,reach),28.f);
        float heat = v.pigment.w * bell(max(-signal,0.f),15.f) * latch;
        float d = length(xy-pulse);
        float3 accent = v.pigment.rgb;
        float3 core = mix(v.lamp, accent*accent, saturate(1.79f*heat*bell(d,14.f)));
        light += core * line + heat * (accent*bell(d,9.3f)*.81f + .58f*bell(d,2.5f));
    }
    return light;
}

// Proximity of the lower edges to the glass. Use the same signed fields
// for the contact shadow, so a curved foot never leaves a square imprint.
float contact(float2 p, constant CastStack& stack, constant CastPane* panes, texture2d_array<float> field) {
    float3 q = float3(p/stack.foot.z,0);
    float nearest = 100.f, shade = 0.f;
    for (uint i=0; i < uint(stack.foot.w); i++) {
        constant CastPane& m = panes[i];
        Stamp s = stamp(m);
        shade = max(shade,occlusion(q,s,m.bounds,i,field));
        float3 query = s.local * (q-s.origin);
        float2 clamped = clamp(query.xy,m.bounds.xy,m.bounds.xy+m.bounds.zw);
        float dist = fieldAt(clamped,m.bounds,i,field).x + length(query.xy-clamped);
        nearest = min(nearest,length(max(0.f,float2(dist,abs(query.z+.5f*s.thickness)-.5f*s.thickness))));
    }
    return bell(nearest,6.1f)*.51f + .27f*bell(nearest,21.f) + .74f*shade;
}

// A pool of transmitted light and the two bright folds the rounded edge
// throws onto the sheet. Project along the same key used by occlusion.
float3 transmittedLight(float2 base, CastView v, float aa) {
    float z = max(0.f,v.spot.z);
    float2 delta = base - v.spot.xy;
    float3 tint = v.pigment.rgb;
    float spread = .82f*v.spot.w + .12f*z;
    float radius = length(delta);
    float spill = .39f*bell(length(float2(radius,.41f*z)),v.spot.w);
    float2 key = float2(.72f,-.55f);
    float2 landing = (delta - z*.68f*key)/spread;
    float along = dot(landing,normalize(key));
    float side = wedge(landing,normalize(key));
    float arch = along + .65f*side*side;
    float width = .066f + .0013f*z + aa/spread;
    float wing = bell(arch,width) + .51f*bell(arch-.21f,width*.48f);
    float fold = bell(side,1.39f)*(.23f*bell(arch,.53f) + .44f*wing);
    float halo = .22f*bell(length(landing*float2(.68f,1)),1.28f);
    return v.pigment.w * (tint*(spill+halo) + mix(tint,float3(1),.29f)*fold);
}

constant Cut slab = {float2(92.5f),12.f,10.f,1.3f,false};

// The faces of each glass sheet are parallel. After travelling through
// one the ray is parallel again, offset by the difference in the two runs.
// Work in projected Y, measuring both intersections at the sheet's own depth.
float refracted(float2 p, constant CastStack& stack, float aa) {
    float4 axes = stack.axes;
    float2 along = axes.yx;
    float2 across = float2(axes.x,-axes.y);
    float slope = axes.z * rsqrt(1.49f*1.49f - axes.z*axes.z);
    float length = slab.depth * slope;
    float shift = slab.depth * axes.z - length * axes.w;
    float2 at = p.x * across;
    for (uint j=0; j<3; j++) {
        float amount = stack.strength[j];
        if (amount <= .001f) continue;
        float2 front = at + along * ((p.y + stack.above[j])/axes.w);
        float2 back = front - length*along;
        float lip = max(cutFace(front,slab),cutFace(back,slab));
        float transmission = 1.f - smoothstep(-slab.bevel-aa,aa,lip);
        p.y += amount * transmission * shift;
    }
    return p.y;
}

float4 tray(Ray ray, CastView v, constant CastStack& s, constant CastPane* panes,
            texture2d_array<float> field, texture2d<float> logo, float3 tint) {
    Cut surface = slab;
    Hit h = traceCut(ray,surface,v.aa);
    if (h.coverage <= 0) return 0.f;
    float3 q = h.point;
    float3 normal = h.normal;
    float wall = 1.f-smoothstep(.15f,.96f,normal.z);
    float3 ref = softboxes(normal,v.eye,q,v.time);
    float df = cutFace(q.xy,surface);
    float aa = max(.26f,v.aa);
    float rim = bell(df+1.12f, max(.61f,aa));
    float high = saturate(.72f + normal.z*.26f - .54f*normal.x);
    float3 light = mix(s.edge.rgb,tint,.24f);
    float distance = saturate(.5f + .0027f*(q.x+q.y));
    float4 sheet = gradient3(s.sheet,.48f,distance);
    float3 face = mix(sheet.rgb, sheet.rgb*tint,.24f)*.88f;
    face += ref * .083f;
    float3 glass = refract(ray.direction,normal,1.f/1.49f);
    float2 rear = q.xy + glass.xy * ((surface.depth + q.z)/max(.29f,-glass.z));
    float lip = cutFace(rear,surface);
    float reflection = smoothstep(-1.6f,1.6f,lip);
    float back = bell(lip+.87f,max(.61f,aa));
    face *= 1.f-.35f*reflection;
    face += light*(.31f*back + .092f*bell(lip,2.39f));
    face += softboxes(-normal,glass,float3(rear,-surface.depth),v.time)*reflection*.18f;
    float sweep = dot(q.xy,float2(.83f,.41f)) + 89.f*sin(.91f*v.time+.29f);
    face += light*(.049f*bell(sweep,18.3f) + .032f*bell(sweep+21.f,3.8f));
    float2 grid = q.xy;
    float etch = bell(sdBox(grid,float2(78.5f),8.f),max(.4f,aa));
    float dash = smoothstep(-.4f,.4f,sin(M_PI_F*.25f*(abs(grid.x)-abs(grid.y))));
    face += light*etch*dash*.26f;
    if (s.foot.w>0 && wall<1.f) {
        float2 base = q.xy-s.foot.xy;
        float contactShade = contact(base,s,panes,field);
        float2 off = (base-float2(13,-6))/float2(53,26);
        float shadow = bell(length(off),1.f);
        face *= 1.f - saturate(.24f*shadow+.56f*contactShade)*v.opacity;
        float2 spill = (base-float2(37,-34))/float2(34,21);
        face += tint * (.142f * v.active * bell(length(spill),1.f));
        if (v.active > .001f) {
            float3 mirror = reflect(-v.eye,float3(0,0,1));
            CastView other = v;
            other.aa = max(.88f,v.aa*2.7f);
            float4 reflection = inscription(Ray{q,mirror},other,s,panes,field,logo,true);
            float amount = .187f * v.active * (1.f - wall) * (.12f+.88f*bell(base.y,39.f));
            face = over(reflection*amount,float4(face,1)).rgb;
        }
        if (any(s.wires > 0)) face += traces(base,s.wires,aa,v);
    }
    float u = saturate(.5f+.00272f*(q.x-q.y));
    float3 side = mix(mix(s.wall[0].rgb,s.wall[1].rgb,u*2.f),
                      mix(s.wall[2].rgb,s.wall[3].rgb,u*2.f-1.f),
                      smoothstep(.47f,.53f,u)) * (.32f+.24f*high);
    side *= .64f + .36f*bell(q.z+3.f,2.1f);
    side += ref * .31f + light * (.39f*bell(q.z+9.3f,max(.61f,aa)) + .076f*bell(q.z+7.6f,.63f));
    side += light * (.124f * bell(q.z+1.81f,.46f) + .14f * bell(sweep,13.f));
    float3 ink = mix(face,side,wall);
    if (v.spot.w > 0) {
        float3 transmitted = transmittedLight((q.xy-s.foot.xy)/s.foot.z,v,aa);
        ink += transmitted * (1.f + .37f*rim + wall*(bell(q.z+7.f,1.58f)-.43f));
    }
    ink += light * (.54f*rim + .23f*bell(normal.z-.55f,.27f));
    float opacity = mix(mix(sheet.a+.07f,.96f,reflection),.93f,wall);
    return float4(shoulder(ink,.71f),1.f) * opacity * h.coverage;
}

fragment float4 relief(Vertex f [[stage_in]], constant Layer& layer [[buffer(0)]],
                       constant float4* spec [[buffer(1)]], texture2d<float> logo [[texture(0)]],
                       texture2d_array<float> field [[texture(1)]]) {
    constant CastStack& stack = *(constant CastStack*)spec;
    constant CastPane* panes = (constant CastPane*)(&stack + 1);
    float4 r = stack.axes;
    float3 v = float3(r.y,r.x,0);
    float3 z = float3(0,0,1);
    float unit = layer.params.x;
    float aa = max(.038f,.71f*1920.f / layer.fx.w / layer.angles.w / unit);
    CastView view = {
        float3(r.x,-r.y,0), v*r.w - z*r.z, v*r.z + z*r.w, layer.colour.rgb, aa,
        layer.fx.z, layer.params.y, layer.params.z, (.42f+.58f*layer.params.z)*layer.params.w,
        stack.spot, stack.pigment
    };
    float alpha = layer.style.w * aperture(f,layer);
    if (alpha <= 0) return 0.f;
    float2 p = (f.local - float2(172,218))/unit;
    p.y = refracted(p,stack,aa);
    // Each sample looks through a different part of a circular aperture.
    // Aim them all at the mark on the top sheet. Convert the sheet's drop on
    // screen to its distance along the optical axis before moving the focus.
    float focus = stack.lens.x + (layer.frame.y + 218.f) * r.w / (unit*r.z);
    float opening = 0.0068f * smoothstep(.72f,2.1f,layer.angles.w);
    float3 angle = opening * (view.right * layer.lens.x + view.down * layer.lens.y);
    float3 aim = view.right * p.x + view.down * p.y + focus * view.eye;
    view.eye = normalize(view.eye - angle);
    Ray ray = { aim + view.eye * (360.f - focus), -view.eye };
    float4 stage = tray(ray,view,stack,panes,field,logo,layer.colour.rgb);
    float4 mark = inscription(ray,view,stack,panes,field,logo,false);
    float4 ink = over(mark,stage);
    if (stack.spot.w > 0) {
        float3 position = stack.spot.xyz * stack.foot.z + float3(stack.foot.xy,0);
        float2 delta = p - float2(dot(position,view.right),dot(position,view.down));
        float distance = length(delta) / (stack.spot.w * stack.foot.z);
        ink.rgb += stack.pigment.rgb * stack.pigment.w * (.078f*bell(distance,1.82f) + .101f*bell(distance,.59f));
    }
    return ink*alpha;
}
