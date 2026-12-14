#pragma once
#include "SceneLighting.h"

struct LocalLight {
    float4 position;
    float4 radiance;
    float4 axis;
    float4 shadow;
};

static float lamp_weight(constant LocalLight &lamp, float3 fromLamp) {
    float d2 = dot(fromLamp, fromLamp);
    float fade = saturate(1.0 - d2 * lamp.position.w);
    if (lamp.axis.w >= -1.0) {
        float cosine = dot(fromLamp, lamp.axis.xyz) * rsqrt(max(d2, 1e-8));
        fade *= smoothstep(lamp.axis.w, mix(lamp.axis.w, 1.0, 0.36), cosine);
    }
    return fade * fade / (0.12 + d2);
}

// Inverse-square falloff with a finite core. A roughness floor bounds the
// subpixel highlights from point sources on near-mirror surfaces.
static float3 local_lighting(constant SceneUniforms &scene, constant LocalLight *lights, float3 world,
                             float3 normal, float3 eye, float3 matte, float3 mirror, float roughness, uint blocked = 0) {
    float3 result = 0.0;
    for (uint i = 0; i < uint(scene.camera.w); i++) {
        // Two bits per light encode the fraction of three disk samples hidden.
        uint hits = (blocked >> (2u * i)) & 3u;
        if (hits == 3u) { continue; }
        constant LocalLight &lamp = lights[i];
        float3 delta = lamp.position.xyz - world;
        if (dot(delta, delta) * lamp.position.w >= 1.0 || dot(delta, normal) <= 0.0) { continue; }
        float3 dir = scene_unit(delta, normal);
        float3 h = scene_unit(dir + eye, normal);
        float nl = saturate(dot(normal, dir)), nv = max(dot(normal, eye), 0.001);
        float nh = saturate(dot(normal, h));
        // Widen the GGX lobe by the apparent source angle.
        float a = max(0.045, roughness * roughness);
        if (lamp.shadow.y > 0.0) {
            a = min(1.0, a + 0.5 * lamp.shadow.y * rsqrt(max(1e-6, dot(delta, delta))));
        }
        float a2 = a * a;
        float width = nh * nh * (a2 - 1.0) + 1.0;
        float ggx = a2 / (M_PI_F * width * width);
        float vis = 0.5 / (nl * sqrt(nv * nv * (1.0 - a2) + a2) + nv * sqrt(nl * nl * (1.0 - a2) + a2));
        float3 f = mirror + (1.0 - mirror) * pow(1.0 - saturate(dot(eye, h)), 5.0);
        result += lamp.radiance.rgb * (nl * lamp_weight(lamp, -delta) * (1.0 - float(hits) / 3.0)) * (matte / M_PI_F + ggx * vis * f);
    }
    return result;
}

// Integrate only the portion of the eye ray inside each source's influence,
// stopping at the visible surface. Haze is independent of distance fog.
static float3 light_haze(constant SceneUniforms &scene, constant LocalLight *lights, float3 ray, float reach) {
    float3 result = 0.0;
    for (uint i = 0; i < uint(scene.camera.w); i++) {
        constant LocalLight &lamp = lights[i];
        if (lamp.radiance.w <= 0.0) { continue; }
        float3 origin = scene.camera.xyz - lamp.position.xyz;
        float along = -dot(origin, ray);
        float disc = along * along - dot(origin, origin) + 1.0 / lamp.position.w;
        if (disc <= 0.0) { continue; }
        float enter = max(0.0, along - sqrt(disc)), exit = min(reach, along + sqrt(disc));
        if (exit <= enter) { continue; }
        float sum = 0;
        if (lamp.axis.w < -1.0) {
            // Point light. Integrate (1 - d²/r²)² / (0.12 + d²) analytically
            // along the chord, applying fog at the closest visible point.
            float q = lamp.position.w, k = 1.0 + 0.12 * q;
            float b = 0.12 + max(0.0, dot(origin, origin) - along * along);
            float2 x = float2(enter, exit) - along;
            float2 integral = k * k * rsqrt(b) * atan(x * rsqrt(b))
                            + x * (q * q * (x * x / 3.0 + b) - 2.0 * k * q);
            sum = max(0.0, integral.y - integral.x)
                * exp(-scene.fog.w * max(0.0, clamp(along, enter, exit) - scene.environment.w));
        } else {
            float step = (exit - enter) / 20.0;
            for (int j = 0; j < 20; j++) {
                float t = enter + (float(j) + 0.5) * step;
                sum += lamp_weight(lamp, origin + t * ray) * exp(-scene.fog.w * max(0.0, t - scene.environment.w));
            }
            sum *= step;
        }
        result += lamp.radiance.rgb * (sum * lamp.radiance.w * 0.025);
    }
    return result;
}

static float sunlight_at(constant SceneUniforms &scene, depth2d<float> shadows, float3 p, float3 receiver = float3(0)) {
    constexpr sampler compare(filter::linear, address::clamp_to_edge, compare_func::less_equal);
    float3 clip = (scene.sunlight * float4(p, 1)).xyz;
    float edge = max(max(abs(clip.x), abs(clip.y)), abs(clip.z * 2 - 1));
    float2 uv = clip.xy * float2(0.5, -0.5) + 0.5;
    float z = clip.z - 0.00014;
    float sun;
    if (scene.zenith.w > 0.0 && any(receiver != 0.0)) {
        // Follow the receiver plane at each tap so grazing light doesn't stripe
        // flat surfaces. The depth span is four times the width of the map.
        float2 slope = (scene.sunlight * float4(receiver, 0)).xy * scene.shadow.x * float2(0.5, -0.5);
        slope /= 4.0 * max(0.08, dot(receiver, scene.lightDirection.xyz));
        float2 a = float2(1.35, 0.55) * (0.5 + scene.lightDirection.w) / shadows.get_width();
        float2 b = float2(-a.y, a.x);
        float da = dot(slope, a), db = dot(slope, b);
        sun = (shadows.sample_compare(compare, uv + a, z + da) + shadows.sample_compare(compare, uv - a, z - da)
             + shadows.sample_compare(compare, uv + b, z + db) + shadows.sample_compare(compare, uv - b, z - db)) * 0.25;
    } else {
        sun = shadows.sample_compare(compare, uv, z);
    }
    return mix(sun, 1.0, smoothstep(0.86, 1.0, edge));
}

// Single scattering in the sunlit portion of the air. Short, jittered steps
// break up bands across narrow shafts without requiring a history buffer.
static float3 sun_beams(constant SceneUniforms &scene, depth2d<float> shadows, float3 dir, float reach, float2 pixel) {
    if (scene.shadow.y <= 0.0) { return 0.0; }
    float phase = pow(saturate(dot(dir, scene.lightDirection.xyz)), 9.0);
    float step = min(reach, scene.shadow.x * 0.8) / 24.0;
    float jitter = fract(52.982 * fract(dot(pixel, float2(0.06711, 0.00584))));
    float light = 0.0;
    for (int i = 0; i < 24; i++) {
        float t = (i + jitter) * step;
        light += sunlight_at(scene, shadows, scene.camera.xyz + dir * t) * exp(-scene.fog.w * t);
    }
    return scene.lightColor.rgb * ((0.08 + phase) * light * step * 0.009 * scene.shadow.y);
}
