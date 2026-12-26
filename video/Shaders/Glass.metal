// Perspective construction lines, registration crosses, and the dashed drops
// from the front and sides. Their spacing follows the stack, including a lift.
float4 board(float2 p, float t, float3 light, float depth, float aa, float4 axes) {
    constexpr float scale = 1.21622366f;
    float2 right = float2(axes.x,-axes.y);
    float2 forward = axes.yx;
    float2 q = (right*p.x + forward*p.y/axes.w)/scale;
    float2 lines = abs(fract(q / 92.5f + .5f) - .5f) * 92.5f;
    float d = min(lines.x, lines.y);
    float2 corner = float2((axes.x+axes.y)*80.5f+12.f,(axes.y-axes.x)*axes.w*80.5f)*scale;
    float middle = (axes.x-axes.y)*80.5f*scale;
    float axis = min(abs(p.x-middle), abs(abs(p.x)-corner.x));
    float grid = (1.f - smoothstep(.12f, .12f + aa * 1.3f, d)) * .2f;
    float drop = smoothstep(0.f, aa * 2.f, sin(p.y * M_PI_F / 4.f)) *
                 (1.f - smoothstep(.1f, aa + .1f, axis)) * .23f;
    float y = p.y - sign(p.x)*corner.y;
    float2 c = float2(abs(abs(p.x) - corner.x), min(abs(y), abs(y-depth)));
    float crosshair = sdBox(c, float2(5,.4f), .1f);
    crosshair = min(crosshair, sdBox(c, float2(.4f,5), .1f));
    float pulse = bell(q.x - 410.f * sin(.87f * t), 110.f);
    float falloff = bell(length((p - float2(0,40)) * float2(.81f, 1)), 231.f);
    float a = (grid * (.7f + pulse * .85f) + drop + .6f * (1.f - smoothstep(-aa,aa,crosshair))) * falloff;
    return float4(light * a, a);
}

// The Operator's motion, projected at macro scale. The wire begins and ends
// underneath the top sheets, with the same short gap up to each ring.
float4 exchange(float2 p, float4 xy, float3 colour, float time) {
    float x = xy.x + 256.f;
    float y = clamp(p.y, xy.y, xy.z);
    float2 end = float2(x, p.y < .5f*(xy.y+xy.z) ? xy.y : xy.z);
    float ring = length(p - end);
    float2 a = p - float2(x, y);
    float path = p.y - xy.y;
    float rhythm = 22.f;
    float dy = rhythm * (fract((path-time*4.f*rhythm)/rhythm+.5f)-.5f);
    float dots = sdBox(float2(a.x,dy),float2(2.2f,5.7f),2.2f);
    float vertical = 1.f - smoothstep(-.8f,.8f, mix(dots,abs(a.x)-2.2f,xy.w));
    vertical *= smoothstep(25.f,26.f,min(p.y-xy.y,xy.z-p.y));
    float stem = (1.f-smoothstep(1.05f,2.1f,abs(p.y-end.y))) *
                 smoothstep(21.f,22.f,x-p.x) * (1.f-smoothstep(69.f,167.f,x-p.x));
    float mark = 1.f - smoothstep(1.38f,2.84f,abs(ring-12.f));
    float pulse = xy.w * (.56f+.44f*cos(time*6.283f));
    float shine = bell(ring - 12.f,12.f)*.54f + .3f * bell(ring,63.f);
    float flash = bell(path - 550.f * fract(time*.93f), 63.f);
    float wire = bell(length(a), 12.f) * (.04f+.43f*flash) * (1.f-xy.w);
    float line = vertical * (.62f + .38f*max(flash, xy.w)) + mark + stem*.46f;
    return float4(colour * (line + shine * (.18f + pulse) + wire), line);
}

// The status ring opens up behind a raised card. Its illuminated point
// crosses the same inclined plane as the turntable in the Moon shot.
float4 orbitLight(float2 p, float4 options, float3 tint, float time) {
    float run = options.x, pulse = options.y, sweep = options.z;
    float tilt = .32f - .17f*sweep - .083f*sin(time*.78f);
    p = turn(p, tilt);
    float ratio = .53f + .07f*cos(time*.62f);
    float2 q = p / float2(1,ratio);
    float radial = max(1.f,length(q));
    float angle = atan2(q.y,q.x);
    float rate = length(q / float2(1,ratio)) / radial;
    float radius = mix(16.f,806.f + 22.f*sweep + 17.f*sin(.39f*time),run);
    float d = (radial-radius) / max(.1f,rate);
    float phase = angle - 5.57f*options.w - .36f*sweep + .55f;
    float visible = sin(angle*2.f-1.6f)*.35f+.65f;
    float key = bell(1.f-cos(phase),.021f);
    float runout = .67f*pow(saturate(.5f+.5f*cos(phase-.28f)),13.f);
    float far = sin(angle*2.f+.82f)*.5f+.5f;
    float line = bell(d,1.12f) * (.141f+.103f*far+.32f*key+.19f*runout);
    float band = bell(d+3.f,11.f) * (.053f+.12f*key+.084f*runout);
    float spill = bell(d+13.f,58.f) * (.029f+.11f*key+.016f*pulse);
    float echo = (radial-radius-54.f) / max(.1f,rate);
    float dash = smoothstep(-.1f,.1f,cos((angle+time*.12f)*84.f));
    float arc = bell(echo,.81f) * (.049f+.042f*far)*dash;
    float2 at = q - float2(cos(angle-phase),sin(angle-phase))*radius;
    float r = length(at*float2(1,ratio));
    float point = .6f*bell(r-6.7f,1.56f) + .09f*bell(r,13.f);
    float3 glass = mix(tint,float3(1),.29f);
    float3 light = tint * (band + spill) + glass * (line + arc);
    return float4(light * visible + point*glass,0.f)*run;
}

// The two arcs in the Signal mark continue into the room, along the plane
// of their glass. The inverse projection keeps each wave on a moving mast.
float4 broadcast(float2 p, float2 timing, float3 tint, float4 axis) {
    float2 local = float2(wedge(p,axis.zw),wedge(axis.xy,p)) / wedge(axis.xy,axis.zw);
    float radius = length(local);
    float aperture = abs(local.y) / max(1.f,radius);
    float cut = 1.f - smoothstep(.44f,.67f,aperture);
    float signal = 0.f;
    float spill = 0.f;
    for (int i=0; i<3; i++) {
        float age = timing.x - float(i) * timing.y;
        float on = smoothstep(0.f,.22f,age) * (1.f-smoothstep(.22f,1.15f,age));
        float d = radius - (58.f + 171.f*age);
        signal += (.39f*bell(d,1.21f) + .062f*bell(d,5.f)) * on;
        spill += .074f*bell(d+2.f,24.f)*on;
    }
    float3 light = mix(tint,1.f,.48f)*signal + tint*spill;
    return float4(light * cut, 0.f);
}

// Camera rays reflected in the windows as they tilt apart. The diffuser on
// the far wall is broad and warm, the two narrow strips are cold overheads.
float4 reflection(Vertex f, constant Layer& layer, float d, float aa) {
    float2 xy = f.position.xy * (1920.f / layer.fx.w);
    float3 angles = layer.angles.xyz * M_PI_F / 180.f;
    float3 normal = float3(0,0,1);
    normal.yz = turn(normal.yz,angles.x);
    normal.xz = turn(normal.xz,angles.y);
    normal.xy = turn(normal.xy,angles.z);
    float3 ray = normalize(float3(xy - layer.camera.zw, -3150.f));
    float3 r = reflect(ray,normal);
    float2 q = turn(r.xy, -.39f);
    float u = q.x + .21f + .07f*r.z;
    float strip = .066f*bell(u,.055f) + .038f*bell(u+.076f,.004f);
    float soft = .086f*bell(q.y-.4f,.19f)*bell(q.x,.24f);
    float3 cool = mix(layer.colour.rgb,1.f,.46f);
    float3 warm = mix(float3(1),float3(1,.92f,.85f),r.z);
    float rim = bell(d+.8f,max(.61f,aa));
    float edge = (.19f + .16f*cos(q.y*13.f) + 4.1f*strip + 1.73f*soft)*rim;
    float pipe = .06f*bell(d+2.3f,.93f) + .026f*bell(d+4.f,6.f);
    if (layer.params.y > .5f) {
        // The highlight underneath the letters follows the crest of their
        // motion as they change into terminal cells.
        float2 p = f.local / layer.frame.zw;
        float slot = (layer.params.x - .22f) / .56f;
        float falloff = bell(p.x - slot, .21f);
        float sweep = bell(p.x + p.y*.074f - slot, .072f);
        float3 lamp = mix(layer.colour.rgb, 1.f, .18f);
        float edgeLight = (.7f + .3f * p.y) * falloff;
        float3 body = (warm * soft + cool * (strip + edge + pipe)) * .45f;
        float face = .046f*sweep + .049f*falloff*bell(d+3.f, 3.2f);
        return float4(body + lamp * (face + .76f*edgeLight*rim + .16f*falloff*bell(d+.4f,1.93f)),0.f);
    }
    return float4(warm * soft + cool * (strip + edge + pipe),0);
}
