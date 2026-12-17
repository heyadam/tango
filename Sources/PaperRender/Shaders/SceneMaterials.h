#pragma once

// UV-space patterns stay attached under animation. Filter each frequency
// against its footprint so small motifs fade to their average in the distance.
static float finish_hash(float2 p) {
    float3 q = fract(p.xyx * float3(0.1031, 0.11369, 0.13787));
    q += dot(q, q.yzx + 19.19);
    return fract((q.x + q.y) * q.z);
}

static float brush_noise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    return mix(mix(finish_hash(i), finish_hash(i + float2(1,0)), f.x),
               mix(finish_hash(i + float2(0,1)), finish_hash(i + 1), f.x), f.y) - 0.5;
}

static void surface_detail(constant ObjectUniforms &object, SceneVertex in, float2 uv,
                           thread float3 &base, thread float3 &normal,
                           thread float &metalness, thread float &roughness) {
    float2 p = uv * object.grain.y;
    float2 dx = dfdx(p), dy = dfdy(p);
    float2 footprint = abs(dx) + abs(dy);
    float pixel = max(max(footprint.x, footprint.y), 0.000001);
    float2 slope = 0.0;
    if (object.grain.x == 1.0) {
        // Two bands of elongated grooves in the direction of the UV tangent.
        float coarse = brush_noise(p * float2(6, 390)) * (1.0 - smoothstep(0.002, 0.009, footprint.y));
        float fine = brush_noise(p * float2(13, 1030)) * (1.0 - smoothstep(0.0005, 0.002, footprint.y));
        float streak = coarse * 0.62 + fine * 0.76;
        base *= 1.0 + streak * 0.29;
        roughness += streak * 0.23;
        slope.y += streak * 0.088;
    } else if (object.grain.x == 2.0) {
        float etch = brush_noise(p * 330.0) * (1.0 - smoothstep(0.002, 0.008, pixel));
        slope += etch * float2(0.16, -0.12);
        roughness += etch * 0.15;
    } else if (object.grain.x == 3.0) {
        // Two-over, two-under twill. The crossing tow bulges along its width.
        float2 tile = p * 36.0;
        float2 cell = floor(tile);
        bool warp = fract((cell.x + cell.y) * 0.25) < 0.5;
        float u = warp ? tile.x : tile.y;
        float across = fract(u) * 2.0 - 1.0;
        float crown = sqrt(saturate(1.0 - across * across));
        float fiber = sin(u * 37.6991) * (1.0 - smoothstep(0.001, 0.004, pixel));
        float contrast = 1.0 - smoothstep(0.009, 0.034, pixel);
        float tow = 0.008 + (warp ? 0.094 : 0.042) * crown + 0.009 * fiber;
        base *= mix(0.058, tow, contrast);
        slope += (warp ? float2(1,0) : float2(0,1)) * ((0.29 * across + 0.04 * fiber) * contrast);
        roughness += contrast * (0.12 * (1.0 - crown) + 0.045 * fiber);
    }

    if (object.scatter.w > 0.0) {
        // Anchor the grain to the mesh, including parts without UVs. Fade
        // frequencies as their projected period approaches one pixel.
        float3 local = (transpose(object.normal) * float4(in.world - object.model[3].xyz, 0)).xyz;
        float3 q = local * (12.0 * object.grain.y);
        float footprint3 = max(length(dfdx(q)), length(dfdy(q)));
        float fleck = 0.0;
        for (int i = 0; i < 4; i++) {
            float weight = 1.0 - smoothstep(0.33, 1.1, footprint3);
            fleck += weight * (scene_noise3(q) - 0.5) / (1.0 + float(i)*0.45);
            q = q * 2.23 + 5.7;
            footprint3 *= 2.23;
        }
        float relief = object.scatter.w * fleck;
        base *= clamp(1.0 + 1.35 * relief, 0.18, 1.9);
        roughness -= 0.24 * relief;
        float3 gx = dfdx(in.world), gy = dfdy(in.world);
        float3 a = cross(gy, normal), b = cross(normal, gx);
        float3 gradient = dfdx(relief) * a + dfdy(relief) * b;
        normal = scene_unit(normal - sign(dot(gx,a)) * gradient * 0.65 / max(max(length(a),length(b)),1e-7), normal);
    }

    if (object.wear.x > 0.0) {
        float scratch = 0.0;
        for (int i = 0; i < 3; ++i) {
            float2 s = p * (6.0 + 3.0 * i);
            float2 cell = floor(s);
            float seed = finish_hash(cell + i * 19.0);
            float a = seed * 6.283185;
            float2 dir = float2(cos(a), sin(a));
            float2 q = fract(s) - 0.5 + 0.14 * (fract(seed * float2(37,53)) - 0.5);
            float len = dot(q, dir);
            float d = dot(q, float2(-dir.y, dir.x)) + len * len * (seed - 0.5) * 0.33;
            float width = max(0.006, pixel * (5.0 + 2.5 * i));
            float line = (1.0 - smoothstep(0.0, width, abs(d))) * (0.006 / width);
            line *= (1.0 - smoothstep(0.08, 0.38, abs(len))) * smoothstep(0.2, 0.64, seed) * object.wear.x;
            slope += float2(-dir.y, dir.x) * sign(d) * line * 0.67;
            scratch += line;
        }
        roughness += scratch * 0.42;
        base = mix(base, float3(0.48), saturate(scratch * 0.42));
    }
    if (object.wear.y > 0.0) {
        float2 cell = p * 2.0 + 0.21;
        float seed = finish_hash(floor(cell));
        float2 local = fract(cell) - 0.5 + 0.22 * (fract(seed * float2(13, 7)) - 0.5);
        float a = seed * 5.2;
        float2 axis = float2(cos(a), sin(a));
        float2 q = float2(dot(local, axis), dot(local, float2(-axis.y,axis.x))) * float2(1.4, 1);
        float mask = (1.0 - smoothstep(0.18, 0.37, length(q))) * (0.28 + 0.67 * seed);
        q.x += 0.55 * q.y * q.y + 0.015 * sin(q.y * 26.0);
        float phase = length(float2(q.x, q.y * 0.75)) * 274.0 + atan2(q.y, q.x + 1e-6);
        float ridges = sin(phase) * (1.0 - smoothstep(0.0018, 0.005, pixel));
        float smudge = saturate(0.72 + brush_noise(p * 18.0) + 0.42 * brush_noise(p * 42.0));
        float oil = object.wear.y * mask * smudge * (0.57 + 0.43 * ridges);
        roughness = mix(roughness, 0.66, oil);
        base *= 1.0 - oil * 0.19;
    }
    if (object.wear.z > 0.0) {
        float3 dn = fwidth(normal);
        float radius = length(fwidth(in.world));
        float curvature = length(dn) / max(1e-6, radius);
        float2 edge = abs(in.uv - 0.5);
        float rim = object.grain.z > 0 ? smoothstep(0.455, 0.497, max(edge.x, edge.y))
                                      : smoothstep(2.5, 8.0, curvature);
        float flecks = brush_noise(p * 88.0) + brush_noise(p * 21.0);
        float worn = object.wear.z * smoothstep(0.1, 0.83, rim + 0.48 * flecks * rim);
        base = mix(base, float3(0.54, 0.52, 0.48), worn);
        roughness = mix(roughness, 0.29, worn);
        metalness = mix(metalness, 0.85, worn);
    }
    // Gradient of the grooves in the surface's own tangent frame.
    float3 s = cross(dfdy(in.world), normal), t = cross(normal, dfdx(in.world));
    float3 u = s * dx.x + t * dy.x, v = s * dx.y + t * dy.y;
    normal = scene_unit(normal + scene_unit(u, float3(0)) * slope.x + scene_unit(v, float3(0)) * slope.y, normal);
    roughness = clamp(roughness, 0.045, 1.0);
}

// Gather a mip-filtered cone of resolved opaque radiance. Use premultiplied
// alpha so a clear scene lets views beneath the glass remain visible.
static float4 frosted_light(texture2d<float> behind, float2 position, float roughness) {
    constexpr sampler blur(filter::linear, mip_filter::linear, address::clamp_to_edge);
    float2 size = float2(behind.get_width(), behind.get_height());
    float radius = max(1.0, min(size.x, size.y) * 0.09 * roughness * roughness);
    float lod = max(0.0, log2(radius) - 0.6);
    float2 uv = position / size;
    float2 x = float2(0.46, 0.17) * radius / size, y = float2(-0.17, 0.46) * radius / size;
    return (behind.sample(blur, uv + x, level(lod)) + behind.sample(blur, uv - x, level(lod))
          + behind.sample(blur, uv + y, level(lod)) + behind.sample(blur, uv - y, level(lod))) * 0.25;
}

// A single-scattering approximation. Estimate the light path from the first
// depth seen by the sun. Without the map, use the authored optical thickness.
static float3 subsurface_light(constant SceneUniforms &scene, constant ObjectUniforms &object,
                               depth2d<float> shadows, float3 world, float nl, float shade, float facing) {
    float path = 1.0;
    if (scene.shadow.x > 0.0) {
        constexpr sampler pick(filter::linear, address::clamp_to_edge);
        float3 clip = (scene.sunlight * float4(world, 1)).xyz;
        if (all(abs(clip.xy) < 1.0) && clip.z > 0 && clip.z < 1) {
            float entry = shadows.sample(pick, clip.xy * float2(0.5, -0.5) + 0.5);
            path = max(0.0, clip.z - entry) * (scene.shadow.x * 4.0);
        }
    }
    float3 tint = object.scatter.rgb;
    float3 transmission = exp(-path * object.wear.w / max(tint, 0.035)) * tint;
    float wrap = saturate((nl + 0.5) / 1.5) / 1.5;
    float back = saturate(-nl) * (0.55 + 0.45 * saturate(facing));
    return wrap * shade + transmission * (back + wrap * (1.0 - shade));
}
