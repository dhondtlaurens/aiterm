#include <metal_stdlib>
using namespace metal;
#include "Effect.h"

// All colour values are sRGB, matching the native bitmap render. Composition
// is premultiplied. Point positions are independent of texture and export size.
struct Layer {
    float4 frame, crop, camera, angles, style, colour, fx, params, clip, mask, lens;
};
struct Vertex {
    float4 position [[position]];
    float2 local;
};

float2 turn(float2 v, float a) {
    return float2(v.x * cos(a) - v.y * sin(a), v.y * cos(a) + v.x * sin(a));
}

constant float imageDetail = .96f;
constant float2 halfGate = float2(960, 540);
constant float2 toNDC = float2(1.f / 960.f, -1.f / 540.f);

float4 projectPoint(constant Layer& l, float2 p) {
    float3 v = float3(p + l.frame.xy - l.camera.xy, l.fx.x) * l.angles.w;
    float3 angles = l.angles.xyz * M_PI_F / 180.f;
    v.yz = turn(v.yz, angles.x);
    v.xz = turn(v.xz, angles.y);
    v.xy = turn(v.xy, angles.z);
    float w = 1.f - v.z / 3150.f;
    // Cast the ray from this point in the aperture. At the focal
    // depth every ray lands at exactly the same projected position.
    v.xy += l.lens.xy * (l.lens.z * w - 1.f);
    float2 ndc = ((l.camera.zw - halfGate) * w + v.xy) * toNDC;
    return float4(ndc, 0, w);
}

vertex Vertex project(constant Layer& l [[buffer(0)]], uint id [[vertex_id]]) {
    float2 corner = float2(id & 1u, id >> 1u);
    float pad = l.style.z * 4.0 + 1.0 / l.angles.w;
    float2 p = mix(float2(-pad), l.frame.zw + pad, corner);
    return { projectPoint(l, p), p };
}

float sdBox(float2 p, float2 size, float radius) {
    float2 q = abs(p) - size + radius;
    return length(max(q, 0.f)) + min(max(q.x, q.y), 0.f) - radius;
}

float noise(float2 p) {
    float3 q = fract(float3(p.xyx) * float3(0.1031, 0.1030, 0.0973));
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}
float bell(float distance, float width) {
    float x = distance / width;
    return exp2(-x * x);
}

float wedge(float2 a, float2 b) { return a.x * b.y - a.y * b.x; }

float aperture(Vertex f, constant Layer& layer) {
    if (layer.mask.w == 0) return 1.f;
    float2 p = f.position.xy * (1920.f / layer.fx.w);
    float radius = fx_headerRadius * (layer.mask.y - layer.mask.x);
    float2 edges = float2(p.x - layer.mask.w, max(layer.mask.x - p.y, p.y - layer.mask.y)) + radius;
    float distance = radius - length(max(0.f, edges)) - min(0.f, max(edges.x, edges.y));
    return smoothstep(-.5f, .5f + layer.mask.z, distance);
}

#include "Glass.metal"
#include "Moon.metal"
#include "Planets.metal"
#include "Crystal.metal"
#include "Relief.metal"

// The dark sweep behind the windows. The caustic ridge uses the same slope
// as the diagonals on AiTerm's isometric stack.
float3 studio(float2 xy, float t, float3 light, float energy) {
    float2 p = (xy - float2(960, 540)) / 1080.f;
    float offset = sin(.4f*t) * .045f;
    float2 axis = turn(p, -.51f);
    float u = axis.y + .25f - .28f * axis.x * axis.x + offset;
    float key = bell(u, .3f) * bell(axis.x + .21f, .85f);
    float edge = bell(u + .125f, .07f) * bell(axis.x + .45f, .73f);
    float bounce = bell(axis.y - .38f, .21f) * bell(axis.x - .61f, .45f);
    float fill = .064f + .022f * bell(length(p), .48f) + .08f * key + .03f * bounce;
    float3 c = light * (fill + energy * (.11f * edge + .04f * key + .055f * bounce));
    return c + (noise(floor(xy)) - .5f) * .0045f;
}

fragment float4 composite(Vertex f [[stage_in]], constant Layer& l [[buffer(0)]], texture2d<float> art [[texture(0)]],
                          texture2d<float> previous [[texture(1)]], constant float4* path [[buffer(1)]]) {
    constexpr sampler filtering(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
    float2 p = f.local, size = l.frame.zw, h = size * .5f;
    float2 uv = p / size;
    float4 ink = l.colour;
    float a = l.style.w * aperture(f,l);
    float t = l.fx.z;
    int mode = int(l.fx.y);
    if (mode == fx_backdrop) return float4(studio(p, t, ink.rgb, l.params.x) * a, a);
    float r = l.style.x, edge = l.style.y, shadow = l.style.z;
    float aa = max(.0001f, length(float2(dfdx(p.x), dfdy(p.y))) * .5f);
    if (mode == fx_guides) return board(p - h, t, ink.rgb, l.params.x, aa, path[0]) * a;
    if (mode == fx_light) {
        float glow = bell(length((p-h) / h), .47f) * a;
        return float4(ink.rgb * glow, 0);
    }
    // Prefilter the interior of a defocused point. Each pupil sample
    // covers a patch of the aperture, keeping type soft between rays.
    float circle = (l.lens.z - f.position.w) * l.lens.w * (l.fx.w / 1920.f);
    // The shutter also integrates over a subpixel circle. Avoid filtering
    // native glyphs twice, but keep a full footprint away from focus.
    float blur = .5f * log2(1.f + .83f * circle * circle);
    float mip = blur - mix(imageDetail, .35f, smoothstep(0.f, 1.8f, abs(circle)));
    if (mode == fx_ring) {
        float2 delta = uv - .5f;
        float disk = 1.f - smoothstep(.44f, .49f, length(delta));
        float4 mark = art.sample(filtering, l.crop.xy + l.crop.zw * (.5f + turn(delta, -l.params.x)), bias(blur));
        // Change the row beneath a spinning mark without re-rendering the glyph.
        return (mark + ink * (1.f - mark.a)) * (disk * a);
    }
    if (mode == fx_flare) {
        float2 at = l.params.xy;
        float unit = 2.f / l.params.z;
        return float4(corona((p-at)*unit,(halfGate-at)*unit,t,ink.rgb)*a,0);
    }
    if (mode == fx_sky) {
        float2 offset = p - l.clip.xy;
        if (path[0].z > 0) {
            float2 room = path[0].xy * .5f - abs(offset);
            a *= smoothstep(-1.f,1.f,room.x) * smoothstep(0.f,50.f,room.y);
        }
        return sky(offset, l.params, ink.rgb, t) * a;
    }
    if (mode == fx_orbitLight) return orbitLight(p - path[0].xy, l.params, ink.rgb, t) * a;
    if (mode == fx_broadcast) return broadcast(p - l.params.xy, l.params.zw, ink.rgb, path[0]) * a;
    if (mode == fx_exchange) return exchange(p, l.params, ink.rgb, t) * a;
    float d = sdBox(p - h, h, r);
    float cover = 1.f - smoothstep(-aa, aa, d);
    if (mode == fx_reflection) return reflection(f, l, d, aa) * (a * cover);
    if (mode == fx_border) {
        float border = cover * smoothstep(-aa - edge, aa - edge, d);
        return float4(ink.rgb, 1.f) * (border * ink.a * a);
    }
    float4 col = art.sample(filtering, l.crop.xy + l.crop.zw * uv, bias(mip)) * float4(ink.rgb * ink.a, ink.a);
    if (mode == fx_label) {
        float coverage = saturate((col.g - path[0].g) / (path[1].g - path[0].g));
        return path[1] * (a * coverage * cover);
    }
    if (mode == fx_pressed) {
        // Only the accent fill dims under a press. Preserve the native
        // text, keycaps and the antialiasing between the two colours.
        float3 axis = ink.rgb - l.params.rgb;
        float glyph = saturate(dot(col.rgb - l.params.rgb,axis) / max(.001f,dot(axis,axis)));
        float3 pressed = mix(path[0].rgb,l.params.rgb,l.params.a);
        col.rgb = mix(pressed,ink.rgb,glyph);
    }
    if (mode == fx_dissolve) {
        float4 old = previous.sample(filtering,l.crop.xy+l.crop.zw*uv,bias(mip));
        col = mix(old,col,l.params.x);
    }
    if (mode == fx_revision) {
        float amount = l.params.x;
        if (l.params.y != l.params.z) {
            // Split the badge and the branch in the gap between them. The
            // letters move only once, revealing the new counts behind them.
            float split = mix(l.params.y,l.params.z,amount);
            float2 offset = float2((l.params.z - split) / size.x,0.f);
            float4 branch = art.sample(filtering,uv+offset,bias(mip));
            float4 old = previous.sample(filtering,float2(min(p.x,l.params.y),p.y)/size,bias(mip));
            if (p.y > h.y && p.x < l.params.w) {
                col = p.x >= split ? branch : mix(old,col,smoothstep(.43f,.96f,amount));
            }
        } else {
            // Waiting gives the title a heavier face. Register the lines at
            // both ends as that extra weight opens up the letter spacing.
            float4 title = path[0];
            float dx = p.x - title.x;
            float2 run = title.yz / mix(title.y,title.z,amount);
            float2 x = dx > -title.w && dx < max(title.y,title.z) + title.w && p.y < h.y
                     ? (title.x + dx*run) / size.x : float2(uv.x);
            float4 old = previous.sample(filtering,float2(x.x,uv.y),bias(mip));
            col = mix(old,art.sample(filtering,float2(x.y,uv.y),bias(mip)),amount);
        }
    }
    if (mode == fx_unfold) {
        // The text and marks on both rows share an origin. Only the ground
        // changes shape. Carry its last empty pixels out to the moving edge.
        float2 at = (l.crop.xy + l.crop.zw * uv) * float2(1.f, l.params.y);
        float4 old = previous.sample(filtering,clamp(at,path[0].xy,path[0].zw),bias(mip));
        // The labels come up only after the whole line has cleared the lip.
        float live = smoothstep(1.f,1.09f,at.y) * smoothstep(1.f,l.params.w,min(p.x,size.x-p.x));
        col = mix(col,path[1],live * (1.f - l.params.z));
        col = mix(old,col,l.params.x);
    }
    if (mode == fx_focus) {
        // Rack focus onto the piece leaving the sheet. Defocus the other
        // controls before the moving frame crosses them.
        float2 delta = p + l.frame.xy - path[0].xy - .5f*path[0].zw;
        float distance = sdBox(delta,.5f*path[0].zw,r);
        float outside = smoothstep(-3.f,17.f,distance) * l.params.x;
        float4 soft = art.sample(filtering, l.crop.xy + l.crop.zw*uv, bias(4.5f));
        col = mix(col, float4(soft.rgb * .69f, soft.a),outside);
        // When the card closes, clear the preceding label before the frame
        // crosses it. Preserve only the line being carried into the terminal.
        if (l.params.y > 0.f) col = mix(col, path[1], smoothstep(-6.f, -1.f, distance) * l.params.y);
    }
    if (mode == fx_pane && path[2].x < 1.f) {
        float4 transition = path[2];
        float t = transition.x;
        if (p.y > transition.y && p.y < transition.z) {
            // Let the first page leave before the next page comes into focus.
            float leave = smoothstep(0.f,.67f,t);
            float arrive = smoothstep(.33f,1.f,t);
            float2 slide = float2(transition.w / size.x,0.f);
            float4 last = previous.sample(filtering,uv+slide*leave,bias(mix(-imageDetail,3.55f,leave)));
            float4 next = art.sample(filtering,uv-slide*(1.f-arrive),bias(mix(3.55f,-imageDetail,arrive)));
            col = mix(mix(last,path[4],leave),next,arrive);
        } else {
            float4 last = previous.sample(filtering,uv,bias(-imageDetail));
            float4 ground = min(last,col);
            col = mix(last,col,smoothstep(.04f,.86f,t));
            float4 line = path[3];
            if (abs(p.y-transition.y) <= line.w+aa) {
                float distance = sdBox(p - line.xy - .5f*line.zw,line.zw*.5f,0.f);
                col = mix(ground,path[5],
                          1.f - smoothstep(-aa,aa,distance));
            }
        }
    }
    if (mode == fx_pane && l.params.w > 0.f && p.y < l.clip.w && p.x >= l.clip.x && p.x <= l.clip.x + l.clip.z) {
        // Match PaneGlow under the lifted mark. Painting the header and the
        // close-up separately here would expose a second, stationary mark.
        float2 header = float2(uv.x, p.y / l.clip.w);
        float falloff = saturate(length((header - float2(.82f,.5f)) / float2(.4f,1.2f)));
        float3 unmarked = mix(path[1].rgb, path[0].rgb, falloff);
        col.rgb = mix(col.rgb, unmarked, l.params.w);
    }
    if (mode == fx_pane && path[6].x > 0.f) {
        float defocus = path[6].x * smoothstep(l.clip.w,l.clip.w + 54.f,p.y);
        float4 soft = art.sample(filtering, uv, bias(4.3f));
        col = mix(col,float4(soft.rgb * .38f,soft.a),defocus);
    }
    if (edge > 0) {
        float rim = smoothstep(-edge - aa, -edge + aa, d);
        float glint = saturate(.5f - uv.y + .22f * cos(uv.x * 6.f + .63f * t));
        col.rgb = mix(col.rgb, float3(1), rim * (.11f + .19f * glint));
    }
    col *= cover;
    if (shadow > 0) {
        float dist = sdBox(p - h - float2(0, shadow * .55f), h, r + shadow * .35f);
        col.a += (1 - col.a) * (.44f * bell(max(dist, 0.f), shadow) + .29f * bell(max(d, 0.f), .31f * shadow));
    }
    if (l.clip.z > 0 && mode != fx_pane) {
        float2 mid = l.clip.xy + .5f * l.clip.zw;
        float cd = sdBox(p + l.frame.xy - mid, .5f * l.clip.zw, 0);
        col *= 1.f - smoothstep(-aa, aa, cd);
    }
    if (mode == fx_feather || mode == fx_pane) {
        float x = f.position.x * (1920.f / l.fx.w);
        float mask = 1.f - smoothstep(l.params.x, l.params.y, x);
        col *= mix(1.f, l.params.z < 0.f ? 1.f-mask : mask, abs(l.params.z));
    }
    return col * a;
}

// Integrate light rather than averaging display values. This quadratic
// transfer keeps a bright point's energy as it crosses several pixels.
kernel void expose(texture2d<float, access::read> image [[texture(0)]],
                   texture2d<float, access::read_write> sum [[texture(1)]],
                   texture2d<float, access::write> result [[texture(2)]],
                   constant uint2& step [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {
    float3 level = image.read(p).rgb;
    float3 total = step.x == 0 ? float3(0) : sum.read(p).rgb;
    total += level * level;
    if (step.x + 1 == step.y) result.write(float4(sqrt(total / float(step.y)), 1),p);
    else sum.write(float4(total,1),p);
}
