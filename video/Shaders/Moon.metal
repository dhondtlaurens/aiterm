// Orbit is a little terminal program in the example project. Its output is a
// grid of glyphs. During the close-up each one has an orbit and a depth of its
// own. Once the type lands on the surface, light and the albedo field travel
// over it in three dimensions. No image, recording or planet texture.

float valueNoise(float2 p) {
    float2 i = floor(p), s = fract(p);
    s = s*s*(3.f - 2.f*s);
    return mix(mix(noise(i), noise(i+float2(1,0)),s.x),
               mix(noise(i+float2(0,1)), noise(i+1.f),s.x),s.y);
}

float terrain(float2 p) {
    float f = .48f * valueNoise(p);
    p = turn(p * 2.12f, .51f);
    f += .26f * valueNoise(p);
    p = turn(p * 2.03f, .9f);
    f += .16f * valueNoise(p);
    f += .1f * valueNoise(p * 2.17f);
    return f;
}

// Sketch the near side's dark maria in longitude and latitude. Bulges and
// islands along their shores stay put as the Moon turns.
float basin(float2 p, float2 centre, float2 radius, float angle = 0.f) {
    float r = length(turn(p - centre, angle) / radius);
    return 1.f - smoothstep(.7f, 1.06f, r);
}

float rays(float2 p, float radius, float reach, float seed) {
    float r = length(p);
    float2 spoke = turn(p / max(r,.001f),seed);
    // Ejecta spreads in irregular fans. Break up each ray with clumps
    // of paler dust close to the impact and sparser ones farther out.
    float clump = terrain(p*11.f + seed);
    float2 across = float2(-spoke.y,spoke.x);
    spoke += across * (.14f * (clump-.5f));
    float spray = pow(valueNoise(9.2f * spoke),2.3f);
    spray *= .33f + .86f * valueNoise(32.f * spoke + 2.8f * r);
    spray *= .12f + smoothstep(.22f,.72f,clump);
    float falloff = .74f * bell(r,reach) + .36f * bell(r,radius*6.f);
    float rim = bell(r-radius, radius*.32f) - .47f * bell(r,radius*.61f);
    return .44f * rim + .22f * bell(r,radius*2.f) + .94f * spray * falloff * smoothstep(.39f*radius, radius,r);
}

// Work in the local tangent plane. A point on the floor sees the sun
// only if the ray clears the rim. A low sun leaves a crescent of light
// on the far wall and casts a long shadow into the bowl.
float pit(float2 p, float3 light) {
    float r = length(p);
    if (r > 1.53f) return 0.f;
    r *= .95f + .105f * valueNoise(3.83f * p);
    float plane = max(.001f,length(light.xy));
    float k = dot(p,light.xy) / plane;
    float exit = sqrt(max(0.f,k*k + 1.f - r*r)) - k;
    float ridge = bell(r-1.f, .119f);
    float wall = bell(r-.793f,.177f);
    float floor = 1.f - smoothstep(.49f,.93f,r);
    float peak = bell(r,.13f);
    float depth = .24f * floor + .087f * wall - .11f * peak;
    float shade = 1.f - smoothstep(-.037f,.05f,exit * light.z - plane * depth);
    float slope = dot(p,light.xy);
    float rim = ridge * (.25f + slope * .31f);
    float hollow = wall * (.11f - .79f * slope);
    float shadow = (.44f * floor + .17f * wall) * shade;
    return rim + hollow + .26f * peak - .13f * floor - shadow;
}

float pocks(float2 p, float3 light) {
    float2 tile = floor(p);
    float scale = noise(tile);
    float radius = .072f + .193f * scale * scale;
    float2 jitter = float2(noise(tile - 197.f), noise(tile + 75.f)) - .5f;
    float2 centre = .5f + (.993f - radius * 2.98f) * jitter;
    float scatter = smoothstep(.17f,.86f,noise(tile - 28.f));
    return pit((fract(p) - centre) / radius, light) * scatter;
}

float albedo(float3 view, float3 sun, float spin, bool close) {
    float3 n = view;
    n.xz = turn(n.xz, spin);
    // In the shadow of the terminator the only light comes from Earth.
    float3 earth = float3(-.26f,.39f,.883f);
    float3 source = normalize(mix(earth,sun,smoothstep(-.12f,.013f,dot(view,sun))));
    source.xz = turn(source.xz,spin);
    float3 east = float3(n.z,0,-n.x) / max(.001f,length(n.xz));
    float3 north = cross(n,east);
    float3 light = float3(dot(east,source),dot(north,source),max(0.f,dot(n,source)));
    float2 ll = float2(atan2(n.x,n.z), asin(clamp(n.y,-1.f,1.f)));
    float2 q = ll + .26f * (float2(terrain(ll*6.28f), terrain(ll*6.8f+8.f)) - .5f);
    float maria = basin(q, float2(-.83f, .20f), float2(.48f, .67f), .37f);
    maria = max(maria, basin(q, float2(-.28f, .57f), float2(.47f, .39f)));
    maria = max(maria, basin(q, float2( .31f, .45f), float2(.23f, .22f)));
    maria = max(maria, basin(q, float2( .53f, .13f), float2(.28f, .21f), .45f));
    maria = max(maria, basin(q, float2(1.02f, .29f), float2(.21f, .14f)));
    maria = max(maria, basin(q, float2( .62f,-.27f), float2(.15f, .12f)));
    maria = max(maria, basin(q, float2( .91f,-.11f), float2(.23f, .23f)));
    maria = max(maria, basin(q, float2(-.29f,-.32f), float2(.25f, .24f)));
    maria = max(maria, basin(q, float2(-.68f,-.45f), float2(.18f, .16f)));
    maria = max(maria, basin(q, float2(-.35f,-.03f), float2(.28f, .22f)));
    float grain = terrain(ll * 17.f);
    float highland = .89f + .62f * (grain - .48f);
    float reflection = mix(highland, .29f + .28f * grain, maria);
    reflection += rays(ll - float2(-.2f, -.755f), .034f, .85f, 2.39f);
    reflection += rays(ll - float2(-.35f, .168f), .036f, .42f, -.51f);
    reflection += .78f * rays(ll - float2(-.82f, .412f), .022f, .24f, 1.41f);
    float relief = pit((ll - float2(-.24f,-1.03f)) / float2(.122f,.064f), light);
    relief += .8f * pit((ll - float2(-.18f,.90f)) / float2(.061f,.042f), light);
    relief += pit((ll - float2(.69f,-.80f))/.047f, light);
    relief += .75f * pit((ll - float2(.21f,-.35f))/.043f, light);
    relief += .73f * pit((ll - float2(-.67f,-.24f))/.039f, light);
    if (close) {
        // Equal-area projection keeps the small craters near the poles
        // from being sheared sideways by longitude.
        float2 plain = n.xy * rsqrt(.5f * (1.f + n.z));
        float3 across = source - n * dot(source,n);
        float2 projected = across.xy - n.xy * (.5f * across.z / (1.f + n.z));
        light.xy = projected * (length(light.xy) / max(.001f,length(projected)));
        relief += pocks(plain * 8.f, light);
        relief += .82f * pocks(turn(plain * 24.f, .91f), float3(turn(light.xy,.91f),light.z));
        relief += .59f * pocks(turn(plain * 51.f, .31f), float3(turn(light.xy,.31f),light.z));
    }
    reflection += relief * (1.f - .63f * maria);
    return clamp(reflection, .15f, 1.14f);
}

// The front orbit meets the apparent edge at a fixed angle to its own
// plane. A letter crossing there catches the same light as the craters.
float2 rimLight(float t) {
    float a = .406f - .023f * min(t, 2.85f);
    a += .10f * (1.f - smoothstep(.82f,1.31f,t));
    a -= .53f * smoothstep(1.62f,2.85f,t);
    return normalize(float2(1.f,a));
}

float3 sunlight(float phase, float t) {
    float2 axis = rimLight(t) * float2(1,-1);
    return float3(axis * sin(phase), -cos(phase));
}

// Integrate a terminal cell before selecting its one glyph. A bright ray
// narrower than a row can travel across the cell instead of blinking on
// and off. Keep the centre sample strongest so small craters stay crisp.
float lunarCell(float3 face, float2 pitch, float3 sun, float spin, float roll, float speed) {
    constexpr float2 corners[] = {float2(-.3f,.16f), float2(.16f,.3f), float2(.3f,-.16f), float2(-.16f,-.3f)};
    // At full speed near the limb the surface travels farther than
    // one screen character in a frame. Spread the samples along its arc.
    constexpr float offset[] = {-.043f,.015f,.043f,-.015f};
    float value = .36f * albedo(face,sun,spin,false);
    for (uint i = 0; i < 4; i++) {
        float2 at = turn(face.xy,offset[i]*speed) + turn(corners[i] * pitch,roll);
        float3 v = normalize(float3(at, sqrt(max(0.f,1.f-dot(at,at)))));
        value += .16f * albedo(v,sun,spin,false);
    }
    return value;
}

struct Letter {
    float4 position [[position]];
    float2 uv;
    float3 ink;
    float alpha;
    float bloom;
    float blur;
    float glyph [[flat]];
    float margin;
};

vertex Letter orbit(constant Layer& l [[buffer(0)]], uint id [[vertex_id]], uint instance [[instance_id]]) {
    const uint columns = lettersWidth, rows = columns / 2u;
    const float2 pitch = float2(2.f/columns, 2.f/rows);
    float2 corner = float2(id & 1u, id >> 1u);
    float2 grid = (float2(instance % columns, instance / columns) + .5f) * pitch - 1.f;
    float d2 = dot(grid,grid);
    if (d2 > 1.f) return {float4(2,2,1,1)};
    float3 n = float3(grid.x, -grid.y, sqrt(max(0.f, 1.f - d2)));
    float time = l.fx.z;
    float gather = l.params.x;
    float seed = noise(grid * 85.7f);
    float hue = noise(grid * -927.f);
    float speed = noise(grid * 724.f + .11f);
    float phase = l.params.z;
    float3 sun = sunlight(phase,time);
    // A view from the other hemisphere turns the shaded body on the
    // observer's image plane. The print head still writes upright letters.
    float3 view = n;
    view.xy = turn(view.xy, l.clip.w);
    float incidence = dot(view,sun);
    float slew = l.clip.z == 0.f ? l.clip.y : 0.f;
    float mountains = lunarCell(view, pitch, sun, l.params.y, l.clip.w, slew);
    float scatter = .6f + .53f * saturate(incidence / max(.05f, n.z + incidence));
    float day = smoothstep(-.04f, .19f, incidence);
    float rim = smoothstep(.8f,1.f,d2);
    float earthshine = .21f + .24f * rim;
    float brightness = mountains * mix(earthshine, scatter, day);
    float diameter = l.frame.z;
    // The line printed under the shell command turns into the leading
    // edge of a ring. The rest of the sky comes into focus behind it.
    float flight = time - .56f;
    float order = noise(grid * 378.f + 1.f);
    float mark = float(int(instance) - int(rows / 2u * columns));
    bool line = mark >= 0.f && mark < 26.f;
    float start = line ? mark * .011f : .45f + .61f * order;
    float visible = smoothstep(-.02f, .06f + (line ? 0.f : .32f), flight - start);
    float launch = line ? smoothstep(.27f, .79f, flight) : 1.f;
    float p0 = mark / 25.f;
    float tilt = .31f + time * .02f;
    float lane = line ? 0.f : step(.67f, hue);
    float radius = 1.76f + lane * .67f + (line ? 0.f : (seed - .5f) * .28f);
    float target = atan2(n.z,n.x);
    float orbit = line ? mix(2.02f,1.16f,p0) : speed * 6.283185f;
    float sweep = fract((orbit - target - 1.5f)*.159155f) * 6.283185f + 1.5f;
    float settle = smoothstep(.34f, .803f, gather - .14f*order + .052f*grid.x);
    float free = 1.f - settle;
    float angle = target + free * (sweep - (flight - .79f) * 1.36f);
    float3 body = float3(cos(angle) * radius, line ? 0.f : (n.y + seed - .5f) * .071f, sin(angle) * radius);
    body.yz = turn(body.yz, .303f);
    body.xy = turn(body.xy, tilt);
    float r = sqrt(max(0.f, 1.f - n.y * n.y));
    body = mix(body, float3(cos(angle) * r,n.y,sin(angle)*r),settle);
    float distance = (body.z - n.z * settle) * .145f;
    float perspective = 1.f / max(.19f,1.f - distance);
    float2 xy = float2(body.x, -body.y) * perspective;
    float scale = perspective * (1.f + free * (line ? .80f : -.22f + .39f*seed));
    float2 sprite = pitch * scale;
    float2 overscan = float2(3, 2);
    float2 expand = mix(float2(1.29f,1.17f), overscan, free);
    float2 uv = (corner - .5f) * expand / overscan + .5f;
    float2 offset = turn((corner - .5f) * sprite * expand, free * ((line ? 0.f : (seed - .5f) * .48f) - tilt));
    float2 p = .5f * diameter * (1.f + xy + offset);
    float4 projected;
    if (l.clip.z > 0) {
        // The first line is on the terminal plane. Lift each corner into
        // the pass through space, where the camera frames the Moon itself.
        projected = float4((p + l.frame.xy - halfGate) * toNDC, 0, 1);
        if (line && launch < 1.f) {
            float2 pen = l.clip.xy + float2((mark + .5f) * l.clip.z, 0);
            float2 cell = pen + (corner - .5f) * atlasCell * expand;
            float4 print = projectPoint(l, cell - l.frame.xy);
            projected = mix(print / print.w, projected, launch);
            projected.y += .0175f * diameter * sin(M_PI_F * launch) * toNDC.y;
        }
    } else {
        projected = projectPoint(l,p);
    }
    float occluded = (1.f - smoothstep(.97f, 1.f, length(xy))) * (1.f - smoothstep(-.18f,.18f,body.z));
    float star = free * (line ? .92f : .36f + .46f*seed);
    brightness = max(brightness,star);
    float colour = saturate(.34f + incidence * .32f + hue * .41f);
    float shimmer = l.params.w * bell(n.x + 1.2f - (time-1.f)*.69f, .07f);
    float3 cold = mix(float3(.31f,.59f,1.f), l.colour.rgb, colour);
    float3 silver = mix(cold, float3(1,.97f,.92f), day*.52f);
    float3 ink = silver * (brightness * 1.25f + .12f * shimmer);
    float fade = visible * (1.f - free * occluded * launch);
    // At speed let the ink describe fine surface features. Base glyph
    // density on the broader lighting, so a ray does not rewrite a row.
    float tone = mix(brightness, mix(.67f * earthshine, .761f * scatter,day), .62f * slew);
    ink *= 1.f + (.31f * brightness - .144f) * slew;
    float index = clamp(tone * 16.f + 4.2f * (hue - .5f), 0.f, 15.f);
    if (line) index = mix(floor(15.f * (.5f - .5f*cos(mark*.33f+.45f))), index, settle);
    float focus = abs(distance) * (line ? .65f : 4.7f);
    float glow = brightness * (.17f + .81f * free) * (line ? (.21f + .79f * launch) : 1.f);
    if (l.clip.z == 0.f) {
        // The terminal writes from the top left. The leading characters
        // cool to their final brightness over the next few rows.
        float printed = l.clip.x - .5f * (grid.y + 1.f) - .021f * (grid.x + 1.f);
        float beam = bell(printed - .076f,.063f);
        fade *= smoothstep(-.014f,.054f,printed);
        ink += float3(.19f,.43f,.65f) * beam * (.28f + .62f*brightness);
        glow += beam * .54f;
    }
    if (free > .01f) {
        float shot = bell(time - 1.64f,.41f) * smoothstep(.43f,1.f,launch);
        float d = length(xy - rimLight(time));
        float hot = shot * bell(d,.173f);
        ink = mix(ink,float3(.95f,.89f,.81f),.34f * hot);
        glow *= 1.f - .47f * hot;
        fade *= 1.f - .61f * hot;
    }
    return {projected, uv, ink, fade, glow, focus, float(index), 1.f};
}

fragment float4 letter(Letter letter [[stage_in]], texture2d<float> art [[texture(0)]], constant Layer& l [[buffer(0)]]) {
    constexpr sampler filtering(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
    float2 uv = float2((floor(letter.glyph) + letter.uv.x) / 16.f, letter.uv.y);
    float mip = letter.blur - 1.08f;
    float2 mask = art.sample(filtering, uv, bias(mip)).ra;
    float2 next = art.sample(filtering, uv + float2(1.f/16.f,0), bias(mip)).ra;
    mask = mix(mask, next, smoothstep(.34f,1.f,fract(letter.glyph)));
    float ink = mask.r;
    float glow = max(mask.g - mask.r,0.f) * letter.bloom;
    float a = letter.alpha * l.style.w * smoothstep(-.5f,.5f,letter.margin);
    return float4(letter.ink * (ink + glow) * a, ink * a);
}

// Constellations mix point lights with very small registration crosses, just
// like the drawing grid behind the pane stack. They sit beyond the lens.
float stars(float2 uv, float k, float time) {
    float2 i = floor(uv / k);
    float2 p = uv - (i + .16f + .68f * float2(noise(i), noise(i+32.f))) * k;
    float bright = noise(i-11.f);
    float twinkle = .66f + .34f * sin(time * 1.82f + noise(i+7.f) * 10.f);
    float size = .55f + .68f * bright;
    float flare = bell(p.x,.61f)*bell(p.y,5.f) + bell(p.y,.61f)*bell(p.x,5.f);
    float dot = bell(length(p),size) + bell(length(p),size*4.f)*.086f;
    return (dot + .33f * flare * smoothstep(.935f,1.f,bright)) * twinkle * smoothstep(.59f,.99f,bright);
}

// A path in the plane of the falling characters. The light moves round it
// from west to east. Projecting the gradient back keeps the line fine even
// where the curve turns almost vertical.
float tracing(float2 p, float2 radii, float angle, float time) {
    float2 xy = turn(p, angle) / radii;
    float a = atan2(xy.y,xy.x);
    float d = (length(xy)-1.f) / max(.0001f, length(xy / radii));
    float dash = smoothstep(-.2f,.2f,sin(a*176.f));
    float point = time * .8f + 1.2f - a;
    float line = bell(d,.83f) * (.13f + dash*.26f);
    float spark = pow(saturate(cos(point)), 650.f);
    float travel = .54f + .46f * cos(2.f*point);
    return line * travel + spark * (.27f * bell(d,.97f) + .14f * bell(d,3.f));
}

// Secondary reflections in the same six-bladed iris. Their centres move
// on the line from the eclipsed sun through the optical centre of the frame.
float3 internalReflections(float2 uv, float2 beam) {
    float2 along = normalize(beam);
    float2 q = float2(dot(uv,along),wedge(along,uv));
    float r = length(beam);
    float2 front = q - float2(.51f*r,0.f);
    float core = bell(length(front),.036f);
    float2 rear = q + float2(.66f*r,0.f);
    float2 h = abs(turn(rear,.21f));
    float six = max(h.x,dot(h,float2(.5f,.866025f)));
    float orient = saturate(.43f - 3.8f * rear.x);
    float edge = .48f * bell(six-.132f,.0095f) + .21f * (1.f-smoothstep(.094f,.147f,six));
    float3 glass = float3(.19f,.44f,.98f) * .17f * core;
    glass += float3(.18f,.52f,.96f) * .136f * edge * orient;
    float2 film = q + float2(1.359f*r,0);
    float distance = length(film);
    float facing = saturate(.5f-1.6f*film.x);
    float3 bloom = float3(.056f,.041f,.021f) * bell(distance,.319f);
    float3 fringe = float3(.08f,.041f,.029f) * bell(distance-.245f,.043f);
    fringe += float3(.012f,.04f,.068f) * bell(distance-.197f,.053f);
    glass += (bloom + fringe) * facing;
    return glass;
}

// The last bright character crosses the limb just as the sun comes up
// behind it. The core is eclipsed. A six-bladed iris spreads the light.
float3 corona(float2 uv, float2 centre, float t, float3 key) {
    float exposure = bell(t - 1.64f,.41f);
    if (exposure < .003f) return float3(0);
    float2 limb = rimLight(t);
    float2 delta = uv - limb * (1.001f - .023f * (1.f - exposure));
    float front = smoothstep(.991f,1.005f,length(uv));
    float r = length(delta);
    float core = bell(r,.023f) * (1.73f * front + .15f);
    float3 white = float3(1,.966f,.92f);
    float3 glow = white * (core + .54f * bell(r,.035f));
    float3 gold = float3(1,.8f,.55f);
    float3 ice = mix(float3(.45f,.56f,1),key,.13f);
    glow += gold * (.35f * bell(r,.12f) + .21f * front * bell(r,.38f));
    glow += ice * (.18f * bell(r,.48f) + .085f * bell(r,1.f));
    float2 p = turn(delta,.17f);
    float rays = 0;
    for (int i = 0; i < 3; i++) {
        rays += bell(p.y, .0026f + .038f*abs(p.x)) * bell(p.x,.17f);
        p = turn(p,M_PI_F/3.f);
    }
    float streak = bell(delta.y,.0015f) * bell(delta.x, .38f);
    glow += white * (.43f * rays + .11f * streak) * exposure;
    glow += internalReflections(uv - centre, limb - centre) * exposure;
    return exposure * glow;
}

float4 sky(float2 p, float4 config, float3 key, float t) {
    float diameter = config.x;
    float2 uv = p * 2.f / diameter;
    float distance = length(uv);
    float time = t;
    float phase = config.z;
    float3 sun = sunlight(phase,time);
    float3 n = float3(uv.x,-uv.y,sqrt(max(0.f,1.f-dot(uv,uv))));
    float rim = max(dot(n.xy,sun.xy),0.f);
    float hemisphere = bell(uv.x - sin(phase), .86f) * bell(uv.y+.21f,.9f);
    float halo = .22f * bell(distance-1.f, .64f) + .2f * bell(distance-1.f, .19f);
    float light = hemisphere * (halo + .14f * bell(distance-1.f, .031f));
    float inside = 1.f - smoothstep(.997f,1.003f,distance);
    float3 shade = float3(.021f,.029f,.048f);
    shade += float3(.018f,.035f,.063f) * bell(t - 1.62f,.70f);
    float2 field = p + float2(7.5f,-3.7f) * time;
    float2 far = turn(field * .47f, .023f * time) - float2(6.6f,-3.2f) * time + 36.f;
    float2 rays = turn(uv, .19f);
    float3 space = shade + key * light * .56f;
    float haze = terrain(.96f * rays + float2(2.1f, 2.5f)) * .7f + .3f;
    space += float3(.033f,.054f,.122f) * bell(rays.y + .15f, .66f) * haze;
    space += float3(.061f,.048f,.025f) * bell(uv.x - 1.f,.67f) * bell(uv.y,.64f);
    space += float3(.22f,.33f,.54f) * rim * bell(distance-1.f,.061f) * bell(t - 2.13f,.64f);
    space += mix(key,1.f,.5f) * (stars(field,48,t) * .46f + stars(far,65,t) * .63f);
    float2 physical = uv * 422.f;
    float tilt = .31f + time * .02f;
    float arcs = .52f * tracing(physical,float2(786,237),tilt,time);
    arcs += .37f * tracing(physical,float2(1060,335),tilt,time-.083f);
    space += mix(key,1.f,.27f) * arcs;

    float3 dark = .72f * shade;
    if (distance < 1.004f) {
        float terrain = albedo(n,sun,config.y,true);
        float day = smoothstep(-.06f,.34f,dot(n,sun));
        float3 silver = mix(float3(.41f,.59f,.89f), float3(.95f,.97f,1.f), day*.83f);
        dark += silver * terrain * (.099f + day * terrain * .291f) * smoothstep(0.f,.77f,config.w);
        dark += key * rim * .071f;
    }
    float3 colour = mix(space, dark, inside);
    colour += mix(key,1.f,.66f) * (.08f + .39f * rim) * bell(distance - 1.f, .0043f);
    return float4(colour + (noise(floor(p))-.5f)*.006f, 1);
}
