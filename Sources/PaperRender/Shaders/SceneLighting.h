#pragma once

#include <metal_stdlib>
using namespace metal;

// `v` made one long, or `fallback` when it has no length to speak of: `normalize` of a
// zero way is not a number, and one such pixel in the light spreads through the glow's
// blur to a whole tile of the picture. A light straight behind a thing makes one (the
// way halfway between it and the eye), as do a degenerate normal and the eye on a surface.
static inline float3 scene_unit(float3 v, float3 fallback) {
    float squared = dot(v, v);
    return squared > 1e-12 ? v * rsqrt(squared) : fallback;
}

struct SceneUniforms {
    float4x4 viewProjection;
    float4 camera;
    float4 lightDirection;
    float4 lightColor; // w: interactive ray budget
    float4 zenith; // w selects standard (0), Softbox (1) or Alpenglow (2)
    float4 horizon;
    float4 ground;
    float4 lampDirection[3];
    float4 lampColor[3];
    float4 settings;
    float4 glowPlace[4];
    float4 glowColor[4];
    float4x4 inverseViewProjection;
    // x: 1 when the surroundings are a picture (an HDRI), y: its turn round the vertical
    // in radians, z: how brightly the surroundings light, w: fog start.
    float4 environment;
    float4 fog;
    float4x4 sunlight;
    float4 shadow; // span, shaft strength, resolved depth for clouds, refinement index
    float4 weather; // rain, snow, seconds, render height
    float4 surfaceWeather; // standing water, settled snow, mist height and density
    float4 wind; // xy: world XZ velocity, z: temporal area-light sample
    float4 clearBounds; // center and radius of mask 2
};

// Apply extinction in linear light, preserving coverage for compositing over other views.
static inline float3 scene_fog(constant SceneUniforms &scene, float3 light, float cover, float distance_) {
    if (scene.fog.w <= 0.0) { return light; }
    float transmittance = exp(-scene.fog.w * max(distance_ - scene.environment.w, 0.0));
    return mix(scene.fog.rgb * cover, light, transmittance);
}

// The surroundings as a picture: the HDRI as it is (sharp, with its mips) and the same
// blurred as a surface of rising roughness gathers it, one level for each fifth of
// roughness from 0.2 to 1 (`environment_prefilter`). Bound at 3 and 4, with sampler 2.
// Where the surroundings are a function, two pixels of no light stand in, unread.
#define SCENE_ENVIRONMENT texture2d<float> radiance [[texture(3)]], texture2d<float> blurred [[texture(4)]], sampler around [[sampler(2)]]
#define SCENE_ENV radiance, blurred, around
#define SCENE_ENV_PARAMS texture2d<float> radiance, texture2d<float> blurred, sampler around

// Where a direction lands on an equirectangular picture: across from the back (-z)
// round through +x, down from straight up.
static float2 scene_equirect(float3 direction) {
    float3 d = scene_unit(direction, float3(0.0, 0.0, -1.0));
    float across = atan2(d.x, -d.z) * (0.5 / M_PI_F) + 0.5;
    float down = acos(clamp(d.y, -1.0, 1.0)) / M_PI_F;
    return float2(across, down);
}

// The light that comes from a direction: sky above, ground below, and the lamps. A rough
// surface gathers light from all round its direction, so for it everything is blurred:
// the horizon softens and each lamp spreads out and dims by as much as it spreads.
// With an HDRI, the picture instead: sharp for a mirror, then its blurred levels.
static inline float3 scene_surroundings(constant SceneUniforms &scene, SCENE_ENV_PARAMS, float3 direction, float roughness) {
    if (scene.environment.x > 0.5) {
        float turn = scene.environment.y;
        float c = cos(turn), s = sin(turn);
        float3 d = float3(c * direction.x + s * direction.z, direction.y, -s * direction.x + c * direction.z);
        float2 at = scene_equirect(d);
        float step_ = saturate(roughness) * 5.0;
        float3 light;
        if (step_ < 1.0) {
            float3 sharp = radiance.sample(around, at, level(0.0)).rgb;
            float3 soft = blurred.sample(around, at, level(0.0)).rgb;
            light = mix(sharp, soft, step_);
        } else {
            light = blurred.sample(around, at, level(step_ - 1.0)).rgb;
        }
        return max(light, float3(0.0)) * scene.environment.z;
    }
    float up = direction.y;
    float soft = mix(0.02, 1.0, roughness);
    float3 sky = mix(scene.horizon.rgb, scene.zenith.rgb, pow(saturate(up), mix(0.45, 1.0, roughness)));
    float3 floor = mix(scene.horizon.rgb, scene.ground.rgb, pow(saturate(-up), mix(0.35, 1.0, roughness)));
    float3 color = mix(floor, sky, smoothstep(-soft, soft, up));
    if (scene.zenith.w == 2.0) {
        // Angular distance squared keeps the solar disc round across the frame.
        float d = max(0.0, 2.0 - 2.0 * dot(direction, scene.lightDirection.xyz));
        float width = 0.00019 + roughness * roughness;
        float disk = (1.0 - smoothstep(width * 0.8, width, d)) * 0.003 / width;
        float halo = 0.0025 / (0.0014 + d + roughness * roughness);
        float height = smoothstep(0.0, 0.34, up);
        color = mix(color, scene.zenith.rgb, height * (1.0 - roughness));
        float3 sun = scene.lightColor.rgb * (disk + halo) * smoothstep(-0.06, 0.02, up);
        return (color + sun) * scene.environment.z;
    }
    for (int index = 0; index < 3; index++) {
        float tight = max(scene.lampDirection[index].w, 1.0);
        float wide = tight / (1.0 + tight * roughness * roughness * 0.5);
        float toward = dot(direction, scene.lampDirection[index].xyz);
        float lobe = exp(wide * (toward - 1.0));
        if (scene.zenith.w == 1.0 && roughness < 0.55 && toward > 0.0) {
            float3 axis = scene.lampDirection[index].xyz;
            float3 right = normalize(cross(float3(0, 1, 0), axis));
            float2 q = abs(float2(dot(direction, right), dot(direction, cross(axis, right))));
            float2 size = index == 1 ? float2(0.10, 0.42) : float2(0.44, 0.16);
            float blur = 0.015 + roughness * 0.7;
            float2 panel = 1.0 - smoothstep(size - blur, size + blur, q);
            lobe = mix(panel.x * panel.y, lobe, smoothstep(0.1, 0.55, roughness));
        }
        color += scene.lampColor[index].rgb * (wide / tight) * lobe;
    }
    return color * scene.environment.z;
}

// Integrate a low bank of mist along the portion of a ray below the
// wind-driven boundary. The soft transition keeps horizontal rays stable.
static inline float3 scene_mist(constant SceneUniforms &scene, float3 light, float cover, float3 point) {
    if (scene.surfaceWeather.w <= 0.0) { return light; }
    float3 ray = point - scene.camera.xyz;
    float2 flow = point.xz - scene.wind.xy * scene.weather.z;
    float top = scene.surfaceWeather.z + 0.22 * sin(flow.x * 0.87 + flow.y * 0.45) + 0.13 * sin(flow.y * 1.39);
    float low = min(point.y, scene.camera.y);
    float fraction = saturate((top - low + 0.35) / (abs(ray.y) + 0.7));
    float extinction = scene.surfaceWeather.w * fraction * length(ray);
    return mix(scene.fog.rgb * cover, light, exp(-extinction));
}
