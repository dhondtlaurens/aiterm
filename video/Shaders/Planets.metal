// The second tab's terminal chart shares the Moon's type atlas. Relative
// sizes are compressed to fit a terminal cell. Every letter stays upright.
vertex Letter planet(constant Layer& l [[buffer(0)]], uint id [[vertex_id]], uint instance [[instance_id]]) {
    const uint columns = planetWidth, rows = columns / 2u;
    const float2 step = float2(2.f/columns, 2.f/rows);
    constexpr float radii[] = { .406f, .547f, .59f, .47f, .812f, .51f, .651f, .63f };
    constexpr float tilt[] = { .02f, .15f, -.34f, -.41f, -.143f, .401f, -1.32f, .26f };
    int index = int(l.params.w);
    float2 corner = float2(id & 1u, id >> 1u);
    float2 cell = float2(instance % columns, instance / columns);
    float2 grid = (cell + .5f) * step - 1.f;
    float2 xy = grid / radii[index];
    float d = dot(xy,xy);
    float2 q = turn(xy,tilt[index]);
    float ring = length(q / float2(1.f,.302f));
    float belt = 0.f;
    if (index == 5) {
        float2 gradient = turn(q / float2(1.f,.302f*.302f),-tilt[index]);
        float footprint = .49f * length(gradient*step) / (radii[index]*ring);
        belt = 1.f - smoothstep(.33f - footprint,.33f + footprint,abs(ring-1.6f));
    }
    float halfCell = length(xy*step)*.47f / radii[index];
    float limb = 1.f - smoothstep(1.f-halfCell, 1.f+halfCell, sqrt(d));
    if (limb < .01f && belt < .01f) return {float4(2,2,1,1)};
    float3 n = float3(xy.x,-xy.y,sqrt(max(0.f,1.f-d)));
    float3 sun = normalize(float3(-.78f,.51f,.72f));
    float lit = dot(n,sun);
    float rim = smoothstep(.72f,1.f,d);
    float light = .23f + .81f*smoothstep(-.34f,.93f,lit) + .24f*rim;
    // The grid and the light stay put. Turn the globe under them.
    // The two gas giants make it around faster than the rocky planets.
    constexpr float speed[] = { .004f, -.072f, .264f, .256f, .639f, .592f, -.368f, .394f };
    float3 sphere = float3(q, n.z);
    sphere.yz = turn(sphere.yz, .13f);
    float latitude = sphere.y;
    float2 globe = float2(atan2(sphere.x, sphere.z) - l.fx.z * speed[index], latitude);
    float seed = noise(grid * 119.f);
    float grain = terrain(globe * 6.7f);
    float mist = terrain(globe * float2(3.2f,15.f));
    float3 a = l.colour.rgb, b = l.params.xyz;
    float3 colour = mix(a,b,grain);
    float level = .78f + .46f*grain;
    switch (index) {
        case 0:
            level *= .67f + .44f*seed;
            level += .45f*pit((globe - float2(-.19f,.17f))/.33f,lit);
            break;
        case 1:
            colour = mix(a,b,smoothstep(.31f,.68f,mist + .09f*globe.x));
            level *= .92f + .15f*mist;
            break;
        case 2: {
            // Start above Africa. It and Europe are turning
            // eastwards as the Americas cross the limb.
            float2 shore = globe + float2(+0.246f, 0) + .21f*(float2(grain,mist) - .5f);
            float africa = basin(shore,float2(.14f,-.265f),float2(.504f,.36f),.1f);
            africa = max(africa,basin(shore,float2(.427f,.149f),float2(.314f,.456f),-.08f));
            africa = max(africa,basin(shore,float2(.638f,-.065f),float2(.23f,.222f)));
            float eurasia = basin(shore,float2(.18f,-.813f),float2(.39f,.21f),.24f);
            eurasia = max(eurasia,basin(shore,float2(1.48f,-.651f),float2(1.27f,.345f)));
            eurasia = max(eurasia,basin(shore,float2(1.278f,-.395f),float2(.165f,.283f)));
            float america = basin(shore,float2(-1.745f,-.699f),float2(.638f,.38f),.056f);
            america = max(america,basin(shore,float2(-1.676f,-.304f),float2(.312f,.12f),-.66f));
            america = max(america,basin(shore,float2(-1.063f,.132f),float2(.39f,.297f),-.39f));
            america = max(america,basin(shore,float2(-1.17f,.502f),float2(.166f,.41f)));
            float land = max(africa, max(america,eurasia));
            float cloud = smoothstep(.562f,.765f,mist+.07f*grain+.038f*q.x);
            float frost = smoothstep(.83f,.962f,abs(latitude) + .085f*(grain-.5f));
            float3 water = a * mix(float3(.64f,.89f,1.f),float3(1.f,1.f,1.f),grain);
            float3 green = b*float3(.527f,1.f,1.f);
            float3 sand = b*float3(1.53f,.96f,.71f);
            float desert = bell(shore.y+.35f,.159f) * .81f;
            colour = mix(water,mix(green,sand,desert),land);
            colour = mix(colour,1.f,saturate(.96f*cloud + frost));
            colour += .18f*float3(.41f,.77f,1.f)*rim;
            level *=  .99f + .22f*cloud - .018f*land;
            break;
        }
        case 3:
            level *= .73f + .56f*smoothstep(.28f,.63f,grain);
            colour = mix(a,b,saturate(.31f+grain)) * float3(1,.94f,.67f);
            colour = mix(colour,1.f,smoothstep(.8f,.94f,abs(latitude)));
            break;
        case 4: {
            float2 spot = globe - float2(-.175f,.175f);
            float r = length(spot / float2(.253f,.162f));
            float stripe = globe.y + .067f*(mist-.5f) - .081f * bell(r,1.f);
            float band = .54f*sin(stripe*16.3f)+.21f*cos(stripe*42.f)+.086f*sin(stripe*63.f);
            colour = mix(a,b,saturate(.58f+band));
            level *= .94f + .21f*band;
            colour = mix(colour,b,.74f*bell(r-1.f,.41f));
            colour = mix(colour,a*float3(1,.41f,.25f),1.f-smoothstep(.69f,1.f,r));
            break;
        }
        case 5:
            colour = mix(a,b,.65f + .24f*sin(16.f*globe.y) + .08f*sin(44.f*globe.y));
            level *= 1.f-.64f * bell(globe.y-.17f,.12f);
            level *= 1.f-.44f*rim;
            if (belt > .01f && (d > 1.f || q.y > 0)) {
                // The lit side throws a shadow behind the sphere onto its rings.
                float3 ray = float3(n.xy, q.y * 3.16f);
                float behind = min(dot(ray,sun),0.f);
                float eclipse = smoothstep(.84f,1.04f,dot(ray,ray)-behind*behind);
                float opacity = d < 1.f ? belt : 1.f;
                float3 dust = mix(b,1.f,.62f + .19f*cos(29.f*ring));
                float bounce = (.82f + .21f*seed) * (1.f-.52f*bell(ring-1.68f,.053f));
                colour = mix(colour,dust,opacity);
                level = mix(level,.945f + .11f*sin(ring*16.f) + .066f*seed,opacity);
                light = mix(light,bounce*(.51f + .49f*eclipse),opacity);
                limb = max(limb,belt);
            }
            break;
        default:
            colour = mix(a,b,.3f + .27f*sin(12.f*globe.y) + .25f*mist);
            if (index == 7) {
                level *= 1.f-.61f*basin(globe,float2(-.32f,.14f),float2(.29f,.138f));
                colour = mix(colour,1.f,.72f*basin(globe,float2(-.41f,.003f),float2(.33f,.081f)));
            }
    }
    // A little light through the far edge of the atmosphere. It stays
    // inside the type, and does not spill onto neighbouring cells or names.
    float limbLight = smoothstep(.57f,.97f,d) * (1.f-smoothstep(-.41f,.03f,lit));
    float gather = index == 0 ? .045f : .152f;
    if (d <= 1.f && (index != 5 || q.y < 0.f || belt < .02f)) {
        light += gather * limbLight;
        colour = mix(colour,mix(a,b,.72f),.42f*limbLight);
    }
    float strength = saturate(level*light);
    if (index == 6) colour = mix(colour, b, .34f*rim);
    float glyph = clamp(3.12f+12.f*strength+2.2f*(seed-.5f),0.f,15.f);
    float2 extent = float2(1.37f,1.18f);
    float2 uv = (corner - .5f)*extent/float2(3,2) + .5f;
    float2 p = (1.f + grid + (corner - .5f)*step*extent) * .5f * l.frame.z;
    float3 ink = colour * (strength*1.34f+.052f);
    float x = l.frame.x + p.x;
    float margin = min(x - l.clip.x, l.clip.x + l.clip.z - x);
    return {projectPoint(l,p),uv,ink,limb,.73f*strength,0.f,glyph,margin};
}
