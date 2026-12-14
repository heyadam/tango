#include "SceneLighting.h"

struct WeatherVertex {
    float4 position [[position]];
    float2 local;
    float4 tint;
    float snow [[flat]];
};

// Repeat a world-space volume around the camera. Fade at its edges and
// near the lens so neither a wrapped drop nor a camera cut leaves a seam.
vertex WeatherVertex weather_vertex(uint id [[vertex_id]], uint instance [[instance_id]],
                                    constant SceneUniforms &scene [[buffer(1)]]) {
    uint drops = uint(scene.weather.x * 24000);
    bool snow = instance >= drops;
    uint seed = snow ? instance - drops + 24000 : instance;
    uint3 h = uint3(seed) * uint3(15485863, 32452843, 49979687) + uint3(17, 71, 97);
    h ^= h >> 16;
    h *= 0x7feb352du;
    h ^= h >> 15;
    float3 random = float3(h) * (1.0 / 4294967296.0);
    float time = scene.weather.z;
    float speed = snow ? 0.55 + random.z * 0.5 : 8.0 + random.z * 3.5;
    float3 velocity = float3(scene.wind.x, -speed, scene.wind.y);
    float3 center = random * 22.0 + velocity * time;
    if (snow) {
        center.xz += 0.22 * sin(float2(1.8, 1.3) * time + random.xy * 74.0);
    }
    float3 relative = (fract((center - scene.camera.xyz) / 22.0 + 0.5) - 0.5) * 22.0;
    float distance = length(relative);
    float fade = smoothstep(0.32, 1.3, distance) * (1.0 - smoothstep(6.0, 11.0, distance));
    float4 clip = scene.viewProjection * float4(relative + scene.camera.xyz, 1);
    float4 trail = scene.viewProjection * float4(velocity, 0);
    float2 axis = trail.xy - clip.xy * (trail.w / max(clip.w, 0.01));
    float2 along = snow ? float2(0, 1) : axis / max(length(axis), 1e-5);
    float2 side = float2(-along.y, along.x);
    float aspect = length(scene.inverseViewProjection[0].xyz) / max(1e-5, length(scene.inverseViewProjection[1].xyz));
    const float2 corners[] = {float2(-1,-1), float2(1,-1), float2(-1,1), float2(-1,1), float2(1,-1), float2(1,1)};
    float2 q = corners[id];
    float size = (0.6 + 0.8 * random.x) * (snow ? 0.027 : 0.004);
    float width = max(size, clip.w * 1.55 / scene.weather.w);
    float height = snow ? width : max(width, length(axis) * 0.005);
    clip.xy += (side * width * q.x + along * height * q.y) / float2(aspect, 1);
    float3 light = mix(float3(0.55, 0.69, 0.92), scene.lightColor.rgb, 0.27);
    // Keep subpixel streaks visible at lower internal resolutions.
    float alpha = fade * (snow ? 0.82 : 0.54) * sqrt(min(1.0, size / width));
    WeatherVertex out;
    out.position = clip;
    out.tint = float4(light * scene.settings.x * alpha, alpha);
    out.snow = snow;
    out.local = q;
    return out;
}

fragment float4 weather_fragment(WeatherVertex in [[stage_in]]) {
    float r = dot(in.local, in.local);
    return in.tint * (1.0 - smoothstep(in.snow * 0.24, 1.0, r));
}
