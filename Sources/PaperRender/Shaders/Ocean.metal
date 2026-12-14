// Displaced water and crest spray share the same spectrum. All lengths are in
// scene units, with gravity measured in meters per second squared.
#include "SceneLights.h"

struct Ocean {
    float4x4 model;
    float4 size;
    float4 wind;
    float4 surface;
    float4 whitecaps;
};

struct Swell {
    float3 place;
    float3 normal;
    float breaking;
    float wake;
};

// Gerstner orbits. The horizontal displacement squeezes crests and broadens
// troughs. Differentiate both components for normals and the horizontal Jacobian.
static Swell ocean_swell(float2 p, constant Ocean &sea, constant float4 *waves, float age) {
    float3 place = float3(p.x, 0.0, p.y);
    float2 slope = 0.0;
    float3 jac = float3(1, 0, 1);
    float wake = 0.0;
    for (uint i = 0; i < 15; i++) {
        float4 wave = waves[i];
        float k = length(wave.xy);
        float2 d = wave.xy / k;
        float omega = sqrt(9.81 * k);
        float angle = dot(wave.xy, p) + wave.w + age * omega;
        float c, s = sincos(angle, c);
        float a = wave.z;
        float chop = sea.wind.z * (i < 6 ? 1.0 : 0.42);
        place.xz -= d * (chop * a * s);
        place.y += a * c;
        slope -= wave.xy * (a * s);
        jac -= float3(d.x * d.x, d.x * d.y, d.y * d.y) * (chop * a * k * c);
        // Compression at an earlier phase gives receding crests a trail of froth.
        wake += chop * a * k * cos(angle + omega * 0.16 * sqrt(sea.size.z));
    }
    float3 dx = float3(jac.x, slope.x, jac.y), dz = float3(jac.y, slope.y, jac.z);
    float3 normal = cross(dz, dx);
    float breaking = 1.0 - normal.y;
    return {place, scene_unit(normal, float3(0,1,0)), breaking, wake};
}

struct OceanVertex {
    float4 position [[position]];
    float3 world;
    float3 normal;
    float2 rest;
    float3 crest;
};

// Spend most triangles near the object's center, stretching the outer rows
// into the distance. Every row is one strip; no vertex buffers to rebuild.
vertex OceanVertex ocean_vertex(uint id [[vertex_id]], uint row [[instance_id]],
                                constant SceneUniforms &scene [[buffer(1)]],
                                constant Ocean &sea [[buffer(2)]], constant float4 *waves [[buffer(3)]]) {
    float2 f = float2(id / 2, row + (id & 1)) * (2.0 / sea.whitecaps.w) - 1.0;
    float2 p = mix(f, f*f*f, 0.87) * sea.size.xy * 0.5;
    Swell w = ocean_swell(p, sea, waves, 0.0);
    float4 world = sea.model * float4(w.place, 1.0);
    return {scene.viewProjection * world, world.xyz, w.normal, p,
            float3(w.breaking, w.wake, w.place.y / max(sea.size.w, 0.0001))};
}

fragment float4 ocean_fragment(OceanVertex in [[stage_in]], constant SceneUniforms &scene [[buffer(1)]],
                               constant Ocean &sea [[buffer(2)]], texture2d<float> detail [[texture(2)]],
                               constant LocalLight *lights [[buffer(6)]], depth2d<float> shadows [[texture(8)]],
                               sampler pick [[sampler(0)]], SCENE_ENVIRONMENT) {
    float3 view = scene_unit(scene.camera.xyz - in.world, float3(0,1,0));
    float shade = scene.shadow.x > 0.0 ? sunlight_at(scene, shadows, in.world) : 1.0;
    float3 sunColor = scene.lightColor.rgb * shade;
    float3 sun = scene.lightDirection.xyz;
    float2 down = sea.wind.xy;
    float2 p = float2(dot(in.rest, float2(down.y, -down.x)), dot(in.rest, down)) / sea.size.z;
    float time = sea.wind.w / sqrt(sea.size.z);
    float strength = saturate(sea.size.w / sea.size.z * 7.0);
    float dist = distance(in.world, scene.camera.xyz);

    // The surface coordinates travel on the orbits. Smaller ripples ride along
    // in two crossing directions. Filter out frequencies smaller than a pixel.
    float footprint = max(length(dfdx(p)), length(dfdy(p)));
    float4 broad = detail.sample(pick, p * 0.82 - float2(0.02, 0.09) * time);
    float2 warped = p + (broad.zx - 0.5) * float2(0.024, 0.006);
    float4 mid = detail.sample(pick, warped * float2(2.2, 3.1) - float2(0.08, 0.23) * time);
    float4 fine = detail.sample(pick, warped.yx * float2(7.2, 4.2) + float2(-0.32, 0.05) * time);
    float4 glint = detail.sample(pick, p * 16.0 - float2(0.09, 0.36) * time);
    float2 ripple = (broad.xy - 0.5) * 0.31 + (mid.xy - 0.5) * 0.34 + (fine.yx - 0.5) * 0.24 + (glint.xy - 0.5) * 0.35;
    float3 n = in.normal;
    n.xz += (ripple.x * float2(down.y, -down.x) + ripple.y * down) * strength;
    n = scene_unit((sea.model * float4(n, 0.0)).xyz, float3(0, 1, 0));
    float facing = saturate(dot(n, view));
    float3 reflected = reflect(-view, n);
    float roughness = sea.surface.w;
    float3 sky = scene_surroundings(scene, SCENE_ENV, reflected, roughness * 0.25);
    float fresnel = 0.0204 + 0.9796 * pow(1.0 - facing, 5.0);
    float3 ambient = scene_surroundings(scene, SCENE_ENV, float3(0,1,0), 1.0);
    float high = saturate(0.4 + (in.crest.z + (mid.z - 0.5) * 0.32) * strength);
    float back = pow(saturate(dot(-view, sun)), 4.0);
    float3 body = sea.surface.rgb * (ambient * (0.19 + high * 0.75)
                + sunColor * (0.045 + saturate(dot(n, sun)) * 0.075));
    // Backlit thin crests transmit more light than the deep troughs.
    body += sea.surface.rgb * sunColor * (back * pow(high, 4.0) * 2.65 * strength);
    // Long waves screen the sky in troughs. Near the sun, haze fills
    // the horizon and catches even very small facets of the moving surface.
    float horizon = pow(saturate(dot(sun, reflected)), 12.0);
    sky += sunColor * horizon * 0.84;
    float3 light = mix(body, sky, fresnel * (0.24 + 0.76 * high));
    float3 halfway = scene_unit(sun + view, n);
    float nh = saturate(dot(n, halfway));
    float a = 0.012 + 0.15 * roughness * roughness + min(footprint, 0.02);
    float spread = 1.0 - nh * nh * (1.0 - a * a);
    light += sunColor * (a * a / max(spread * spread, 1e-8)) * (0.006 + fresnel * 0.06);

    // White water forms only where the horizontal area collapses. A second,
    // more porous layer follows the passing crest in material coordinates.
    float2 torn = warped + 0.009 * (mid.ba - float2(0.5, 0.2)) + 0.003 * (fine.xy - 0.5);
    float4 lace = detail.sample(pick, torn * float2(1.9, 2.8) + 0.017 * time);
    float4 bubbles = detail.sample(pick, torn * 9.1 - 0.027 * time);
    float foam = sea.whitecaps.x;
    float air = (lace.b - 0.5) * 1.45 + (bubbles.b - 0.5) * 0.9 + (mid.b - 0.5) * 0.55;
    float pores = lace.a * 0.22 + bubbles.a * 0.16;
    float broken = smoothstep(0.69, 0.9, in.crest.x + air + pores + (foam - 1.0) * 0.24);
    float trail = smoothstep(0.62, 0.92, in.crest.y * 0.57 + air + pores) * 0.55;
    float cover = saturate((broken + trail) * foam * strength) * (0.57 + 0.43 * smoothstep(0.32, 0.65, bubbles.b + pores));
    float3 froth = (ambient * float3(0.26,0.46,0.59) + sunColor * (0.046 + saturate(dot(n, sun)) * 0.31 + back * 0.062))
                 * (0.13 + 0.72 * bubbles.b + pores + 0.45 * fine.x + 0.49 * glint.g);
    light = mix(light, froth, cover);
    light += local_lighting(scene, lights, in.world, n, view, mix(sea.surface.rgb, float3(0.8), cover), float3(0.0204), roughness);
    light = scene_fog(scene, light, 1.0, dist) + light_haze(scene, lights, -view, dist);
    light += sun_beams(scene, shadows, -view, dist, in.position.xy);
    return float4(light * scene.settings.x, 1.0);
}

struct Drop {
    float4 position [[position]];
    float size [[point_size]];
    float opacity;
    float sparkle;
};

static float ocean_random(uint v) {
    v ^= v >> 16; v *= 0x7feb352du; v ^= v >> 15; v *= 0x846ca68bu; v ^= v >> 16;
    return float(v & 0xffffff) / 16777216.0;
}

vertex Drop spray_vertex(uint id [[vertex_id]], constant SceneUniforms &scene [[buffer(1)]],
                         constant Ocean &sea [[buffer(2)]], constant float4 *waves [[buffer(3)]]) {
    // Reconstruct the surface at launch, then follow a ballistic arc. A drop
    // stays attached to that event even as the crest moves away underneath it.
    float life = 0.19 * sqrt(sea.size.z);
    float clock = sea.wind.w / life + ocean_random(id);
    float age = fract(clock) * life;
    uint key = id * 17u + as_type<uint>(floor(clock)) * 131u;
    float2 place = (float2(ocean_random(key+1), ocean_random(key+2)) - 0.5) * min(sea.size.xy, sea.size.z * 2.6);
    Swell w = ocean_swell(place, sea, waves, age);
    float crest = smoothstep(0.38, 0.78, w.breaking);
    float speed = sqrt(9.81 * sea.size.w);
    float2 lateral = sea.wind.xy * (0.39 + ocean_random(key+3) * 0.55) + w.normal.xz * 0.22;
    w.place.xz += speed * age * lateral;
    w.place.y += age * (speed * (0.17 + pow(ocean_random(key+4), 1.8) * 0.68) - 4.905 * age);
    float4 clip = scene.viewProjection * sea.model * float4(w.place, 1);
    float size = sea.whitecaps.z * sea.size.z * (0.00068 + 0.00245 * ocean_random(key+5)) / max(clip.w, 0.1);
    float opacity = crest * sea.whitecaps.y * smoothstep(0.0, 0.07, fract(clock)) * (1.0 - smoothstep(0.35, 1.0, fract(clock)));
    if (opacity < 0.005) { clip = float4(2,2,2,1); }
    return {clip, clamp(size, 1.0, 14.0), saturate(opacity), ocean_random(key+6)};
}

fragment float4 spray_fragment(Drop in [[stage_in]], float2 uv [[point_coord]],
                               constant SceneUniforms &scene [[buffer(1)]]) {
    float fade = 1.0 - smoothstep(0.08, 0.5, length(uv - 0.5));
    float alpha = in.opacity * fade;
    float3 sparkle = scene.horizon.rgb * scene.environment.z * float3(0.43,0.66,0.8)
                   + scene.lightColor.rgb * pow(in.sparkle, 3.0) * 0.64;
    return float4(sparkle * scene.settings.x, 1.0) * alpha;
}

// Bake a seamless tile once. RG holds short wave slopes, B the distribution
// of entrained air, A the ridges between neighbouring bubbles.
static float2 ocean_hash(int2 cell, int period) {
    uint2 wrapped = uint2((cell + period) % period);
    uint key = wrapped.x * 27191u + wrapped.y * 541u;
    return float2(ocean_random(key), ocean_random(key + 731u));
}

static float ocean_value(float2 p, int period) {
    float2 v = p * float(period);
    int2 c = int2(floor(v));
    float2 t = smoothstep(0.0, 1.0, fract(v));
    return mix(mix(ocean_hash(c, period).x, ocean_hash(c + int2(1,0), period).x, t.x),
               mix(ocean_hash(c + int2(0,1), period).x, ocean_hash(c + 1, period).x, t.x), t.y);
}

kernel void ocean_detail(texture2d<float, access::write> tile [[texture(0)]], uint2 id [[thread_position_in_grid]]) {
    float2 p = (float2(id) + 0.5) / float(tile.get_width());
    float2 slope = 0.0;
    for (uint i = 0; i < 48; ++i) {
        float angle = (ocean_random(i + 789u) - 0.5) * 2.75;
        float2 dir = float2(sin(angle), cos(angle));
        float2 k = round(dir * (7.0 * exp2(float(i) / 10.0)));
        slope += dir * cos(2.0 * M_PI_F * (dot(k, p) + ocean_random(i)));
    }
    float air = ocean_value(p, 5) * 0.31 + ocean_value(p, 13) * 0.24 + ocean_value(p, 31) * 0.19
              + ocean_value(p, 79) * 0.15 + ocean_value(p, 173) * 0.11;
    const int cells = 24;
    float2 q = p * float(cells);
    float first = 8.0, second = 8.0;
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            int2 c = int2(floor(q)) + int2(x, y);
            float d = distance(q, float2(c) + ocean_hash(c, cells));
            second = min(second, max(d, first));
            first = min(first, d);
        }
    }
    tile.write(float4(0.5 + 0.061 * slope, air, exp(-9.0 * (second - first))), id);
}
