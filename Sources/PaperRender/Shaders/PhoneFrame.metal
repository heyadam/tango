// 3D iPhone 18 Pro hardware chassis, studio PBR shading, dynamic shadow, and cover-glass
// reflections. Compiled at build time into PaperRender's default.metallib.

#include <metal_stdlib>
using namespace metal;

struct PhoneUniforms {
    float4x4 model;
    float4x4 normalMatrix;
    float4x4 viewProjection;
    float4 camera;          // xyz = camera in stage space, w = scale
    float4 finish;          // x: 0 = Natural Titanium (light), 1 = Black Titanium (dark), y: tiltAmount (0..1), z: shadowOpacity, w: unused
    float4 stage;           // xy = stageSize (pt), zw = bodyHalfSize (pt, scaled)
    float4 shadowParams;    // xy = shadowOffset (stage pt), z = cornerRadius (stage pt), w = blurRadius (stage pt)
};

struct PhoneVertexIn {
    float3 position [[attribute(0)]];
    float3 normal [[attribute(1)]];
    float2 uv [[attribute(2)]];
    uint material [[attribute(3)]];
};

struct PhoneVertexOut {
    float4 position [[position]];
    float3 worldPos;
    float3 worldNormal;
    float3 localPos;
    float2 uv;
    uint material [[flat]];
};

// Material IDs matching `PhoneMaterialID` in PhoneFrameGeometry.swift.
constant uint MAT_TITANIUM_RAIL    = 0u;
constant uint MAT_TITANIUM_BUTTON  = 1u;
constant uint MAT_CAMERA_CONTROL   = 2u;
constant uint MAT_BLACK_BEZEL      = 3u;
constant uint MAT_OLED_BACKING     = 4u;
constant uint MAT_REAR_MATTE_GLASS = 5u;
constant uint MAT_CAMERA_PLATEAU   = 6u;
constant uint MAT_CAMERA_RING      = 7u;
constant uint MAT_CAMERA_LENS      = 8u;
constant uint MAT_EARPIECE_MESH    = 9u;
constant uint MAT_ISLAND_BODY      = 10u;
constant uint MAT_FRONT_LENS       = 11u;
constant uint MAT_FLASH_DIFFUSER   = 12u;
constant uint MAT_LIDAR_SCANNER    = 13u;

static inline float3 phone_unit(float3 v, float3 fallback) {
    float sq = dot(v, v);
    return sq > 1e-12 ? v * rsqrt(sq) : fallback;
}

static inline float3 phone_aces(float3 x) {
    const float a = 2.51;
    const float b = 0.03;
    const float c = 2.43;
    const float d = 0.59;
    const float e = 0.14;
    return saturate((x * (a * x + b)) / (x * (c * x + d) + e));
}

static inline float3 phone_srgb(float3 linear) {
    float3 lo = linear * 12.92;
    float3 hi = 1.055 * pow(max(linear, float3(0.0)), float3(1.0 / 2.4)) - 0.055;
    return select(hi, lo, linear <= 0.0031308);
}

// Analytical studio environment tuned for metallic hardware photography:
// overhead softbox, grazing left/right edge rim lights, rear fill, and soft horizon.
static float3 phone_studio_env(float3 d, float roughness, bool isDark) {
    float3 dir = phone_unit(d, float3(0.0, 1.0, 0.0));
    float r = clamp(roughness, 0.03, 1.0);

    float3 zenith  = isDark ? float3(0.36, 0.38, 0.44) : float3(0.72, 0.74, 0.78);
    float3 horizon = isDark ? float3(0.22, 0.23, 0.26) : float3(0.56, 0.56, 0.58);
    float3 ground  = isDark ? float3(0.08, 0.085, 0.10) : float3(0.26, 0.25, 0.24);

    float up = dir.y;
    float soft = mix(0.06, 0.9, r);
    float3 sky = mix(horizon, zenith, pow(saturate(up), mix(0.5, 1.0, r)));
    float3 flr = mix(horizon, ground, pow(saturate(-up), mix(0.4, 1.0, r)));
    float3 col = mix(flr, sky, smoothstep(-soft, soft, up));

    // 1. Broad overhead softbox strip (sweeps glossy reflections down the chassis)
    float3 lTop = normalize(float3(-0.18, 0.76, 0.62));
    float pTop = mix(42.0, 2.2, r * r);
    float sTop = pow(saturate(dot(dir, lTop)), pTop);
    col += (isDark ? float3(3.4, 3.5, 3.8) : float3(3.8, 3.75, 3.65)) * sTop * mix(1.0, 0.28, r);

    // 2. Left grazing rim light (illuminates left chamfer & Action/Volume buttons)
    float3 lLeft = normalize(float3(-0.90, 0.18, 0.40));
    float pRim = mix(28.0, 2.5, r * r);
    float sLeft = pow(saturate(dot(dir, lLeft)), pRim);
    col += (isDark ? float3(2.8, 2.95, 3.3) : float3(2.4, 2.42, 2.48)) * sLeft * mix(1.0, 0.25, r);

    // 3. Right grazing rim light (illuminates right chamfer, Power & Camera Control)
    float3 lRight = normalize(float3(0.90, -0.10, 0.42));
    float sRight = pow(saturate(dot(dir, lRight)), pRim);
    col += (isDark ? float3(2.3, 2.35, 2.6) : float3(2.0, 1.98, 1.95)) * sRight * mix(1.0, 0.25, r);

    // 4. Lower-front subtle bounce card (keeps bottom chamfer alive)
    float3 lLow = normalize(float3(0.15, -0.78, 0.60));
    float sLow = pow(saturate(dot(dir, lLow)), mix(14.0, 2.0, r * r));
    col += (isDark ? float3(0.9, 0.92, 1.0) : float3(1.1, 1.08, 1.04)) * sLow * mix(0.8, 0.25, r);

    // 5. Rear softbox for 360° back-of-phone inspection
    float3 lBack = normalize(float3(0.28, 0.50, -0.82));
    float sBack = pow(saturate(dot(dir, lBack)), mix(30.0, 2.5, r * r));
    col += (isDark ? float3(2.6, 2.7, 2.9) : float3(3.0, 2.95, 2.88)) * sBack * mix(1.0, 0.28, r);

    return col;
}

static float3 phone_direct_light(float3 N, float3 V, float3 L, float3 lightCol, float3 albedo, float metalness, float roughness) {
    float NdotL = saturate(dot(N, L));
    if (NdotL <= 1e-4) return float3(0.0);
    float NdotV = max(dot(N, V), 1e-4);
    float3 H = phone_unit(V + L, N);
    float NdotH = saturate(dot(N, H));
    float VdotH = saturate(dot(V, H));

    float a = max(roughness * roughness, 0.002);
    float a2 = a * a;
    float denom = (NdotH * NdotH * (a2 - 1.0) + 1.0);
    float D = a2 / (M_PI_F * denom * denom + 1e-6);

    float k = (roughness + 1.0);
    k = (k * k) * 0.125;
    float G = (NdotV / (NdotV * (1.0 - k) + k)) * (NdotL / (NdotL * (1.0 - k) + k));

    float3 F0 = mix(float3(0.04), albedo, metalness);
    float3 F = F0 + (1.0 - F0) * pow(1.0 - VdotH, 5.0);

    float3 kD = (1.0 - F) * (1.0 - metalness);
    float3 diffuse = kD * albedo / M_PI_F;
    float3 spec = (D * G * F) / (4.0 * NdotV * NdotL + 1e-4);
    return (diffuse + spec) * lightCol * NdotL;
}

// Signed distance to a rounded box (negative inside, 0 on border).
static inline float phone_sd_rounded_box(float2 p, float2 b, float r) {
    float2 q = abs(p) - b + r;
    return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

// Signed distance to a horizontal capsule centered at origin.
static inline float phone_sd_capsule_x(float2 p, float halfStraight, float r) {
    p.x -= clamp(p.x, -halfStraight, halfStraight);
    return length(p) - r;
}

// MARK: - Vertex Shaders

vertex PhoneVertexOut phone_vertex(PhoneVertexIn in [[stage_in]],
                                   constant PhoneUniforms &u [[buffer(1)]]) {
    PhoneVertexOut out;
    float4 world = u.model * float4(in.position, 1.0);
    out.position = u.viewProjection * world;
    out.worldPos = world.xyz;
    out.worldNormal = (u.normalMatrix * float4(in.normal, 0.0)).xyz;
    out.localPos = in.position;
    out.uv = in.uv;
    out.material = in.material;
    return out;
}

// Minimal depth-only vertex shader for Pass 2's screen aperture mask.
vertex float4 phone_depth_vertex(PhoneVertexIn in [[stage_in]],
                                 constant PhoneUniforms &u [[buffer(1)]]) {
    float4 world = u.model * float4(in.position, 1.0);
    return u.viewProjection * world;
}

// Fullscreen stage quad vertex shader for the analytical soft drop shadow.
struct ShadowVertexOut {
    float4 position [[position]];
    float2 stagePos;
};

vertex ShadowVertexOut phone_shadow_vertex(PhoneVertexIn in [[stage_in]],
                                           constant PhoneUniforms &u [[buffer(1)]]) {
    ShadowVertexOut out;
    out.position = float4(in.position.xy, 0.999, 1.0);
    // Map NDC [-1, 1] -> centered stage points [-W/2, +W/2] x [-H/2, +H/2]
    out.stagePos = in.position.xy * (u.stage.xy * 0.5);
    return out;
}

// MARK: - Fragment Shaders

fragment float4 phone_fragment(PhoneVertexOut in [[stage_in]],
                               constant PhoneUniforms &u [[buffer(1)]]) {
    bool isDark = u.finish.x > 0.5;
    float3 N = phone_unit(in.worldNormal, float3(0.0, 0.0, 1.0));
    float3 V = phone_unit(u.camera.xyz - in.worldPos, float3(0.0, 0.0, 1.0));
    float3 p = in.localPos;

    // Base PBR parameters per material ID.
    float3 albedo = float3(0.5);
    float metalness = 0.0;
    float roughness = 0.3;
    float3 extraGlow = float3(0.0);

    // Titanium finish palette: Natural Titanium (Light mode) vs Black Titanium (Dark mode).
    float3 tiBase   = isDark ? float3(0.165, 0.172, 0.192) : float3(0.71, 0.695, 0.665);
    float3 tiButton = isDark ? float3(0.185, 0.192, 0.215) : float3(0.74, 0.725, 0.695);
    float3 rearBase = isDark ? float3(0.075, 0.078, 0.088) : float3(0.68, 0.668, 0.645);
    float3 platBase = isDark ? float3(0.115, 0.120, 0.134) : float3(0.64, 0.628, 0.605);

    switch (in.material) {
        case MAT_TITANIUM_RAIL: {
            // Subtle brushed titanium micro-grain along the perimeter direction.
            float brush = sin(p.z * 5.2 + sin(in.uv.x * 180.0) * 0.35) * 0.5 + 0.5;
            albedo = tiBase * mix(0.95, 1.05, brush);
            metalness = isDark ? 0.92 : 0.90;
            roughness = mix(isDark ? 0.25 : 0.27, isDark ? 0.33 : 0.35, brush);

            // Procedural antenna band breaks (matte dark polymer flush with rail).
            bool sideBand = (abs(p.x) > 205.0) && (abs(abs(p.y) - 368.0) < 3.4);
            bool topBand  = (p.y > 442.0) && (abs(p.x - 118.0) < 3.4);
            bool botBand  = (p.y < -442.0) && (abs(p.x + 118.0) < 3.4);
            if (sideBand || topBand || botBand) {
                albedo = isDark ? float3(0.045, 0.047, 0.052) : float3(0.38, 0.37, 0.36);
                metalness = 0.06;
                roughness = 0.58;
            }

            // Bottom edge USB-C port, pentalobe screws, and speaker/mic micro-perforations.
            if (p.y < -446.0 && abs(p.z + 24.0) < 16.0) {
                float2 bz = float2(p.x, p.z + 24.0);
                // USB-C recessed opening
                float dUsb = phone_sd_capsule_x(bz, 17.5, 7.6);
                if (dUsb < 0.0) {
                    albedo = float3(0.008, 0.008, 0.010);
                    metalness = 0.25;
                    roughness = 0.65;
                    // Inner metallic contact tongue
                    float dTongue = phone_sd_capsule_x(bz, 12.0, 2.0);
                    if (dTongue < 0.0) {
                        albedo = float3(0.28, 0.27, 0.25);
                        metalness = 0.85;
                        roughness = 0.30;
                    }
                } else if (dUsb < 1.6) {
                    // Subtle machined chamfer collar around USB-C port
                    albedo = tiBase * 0.62;
                    roughness = 0.22;
                }
                // Pentalobe screws at x = ±42
                float dScrew = length(float2(abs(bz.x) - 42.0, bz.y)) - 2.6;
                if (dScrew < 0.0) {
                    albedo = tiBase * 0.42;
                    metalness = 0.90;
                    roughness = 0.24;
                }
                // Right speaker holes (5) & Left mic holes (3)
                if (bz.x > 62.0 && bz.x < 122.0) {
                    float slot = round((bz.x - 70.0) / 11.5);
                    if (slot >= 0.0 && slot <= 4.0) {
                        float hx = 70.0 + slot * 11.5;
                        if (length(float2(bz.x - hx, bz.y)) < 2.7) {
                            albedo = float3(0.006, 0.006, 0.008);
                            metalness = 0.0;
                            roughness = 0.9;
                        }
                    }
                } else if (bz.x < -62.0 && bz.x > -102.0) {
                    float slot = round((-bz.x - 70.0) / 11.5);
                    if (slot >= 0.0 && slot <= 2.0) {
                        float hx = -(70.0 + slot * 11.5);
                        if (length(float2(bz.x - hx, bz.y)) < 2.7) {
                            albedo = float3(0.006, 0.006, 0.008);
                            metalness = 0.0;
                            roughness = 0.9;
                        }
                    }
                }
            }
            break;
        }
        case MAT_TITANIUM_BUTTON: {
            albedo = tiButton;
            metalness = 0.94;
            roughness = isDark ? 0.22 : 0.24;
            break;
        }
        case MAT_CAMERA_CONTROL: {
            // Smooth glossy sapphire crystal capacitive button with thin titanium edge.
            albedo = isDark ? float3(0.035, 0.038, 0.048) : float3(0.22, 0.225, 0.24);
            metalness = 0.25;
            roughness = 0.06;
            break;
        }
        case MAT_BLACK_BEZEL: {
            // Deep obsidian Ceramic Shield glass border around the OLED display.
            albedo = float3(0.008, 0.008, 0.010);
            metalness = 0.0;
            roughness = 0.05;
            break;
        }
        case MAT_OLED_BACKING: {
            albedo = float3(0.004, 0.004, 0.005);
            metalness = 0.0;
            roughness = 0.4;
            break;
        }
        case MAT_REAR_MATTE_GLASS: {
            // Frosted color-infused rear glass with ultra-subtle micro-sparkle texture.
            albedo = rearBase;
            metalness = isDark ? 0.12 : 0.14;
            roughness = 0.44;
            break;
        }
        case MAT_CAMERA_PLATEAU: {
            albedo = platBase;
            metalness = isDark ? 0.45 : 0.55;
            roughness = 0.28;
            break;
        }
        case MAT_CAMERA_RING: {
            albedo = tiButton;
            metalness = 0.95;
            roughness = 0.18;
            break;
        }
        case MAT_CAMERA_LENS: {
            // Multi-coated sapphire camera optics: deep obsidian barrel, subtle optical glass ring & crisp specular pinpoint.
            float2 c = (in.uv - 0.5) * 2.0;
            float r = length(c);
            albedo = float3(0.004, 0.005, 0.009);
            metalness = 0.08;
            roughness = 0.035;
            // Subtle inner stepped optical ring & deep multi-layer AR coating glint
            float outerRim = smoothstep(0.92, 0.80, r) * smoothstep(0.68, 0.78, r);
            float iris = smoothstep(0.56, 0.44, r) * smoothstep(0.26, 0.36, r);
            float pupil = smoothstep(0.24, 0.14, r);
            float glintAngle = dot(V.xy, normalize(c + float2(0.001))) * 0.5 + 0.5;
            float3 coat = mix(float3(0.025, 0.085, 0.20), float3(0.10, 0.045, 0.19), glintAngle);
            extraGlow += float3(0.05, 0.055, 0.065) * outerRim * 0.45;
            extraGlow += coat * iris * (0.20 + 0.40 * pow(saturate(dot(N, V)), 2.0));
            extraGlow *= (1.0 - pupil * 0.85);
            // Crisp sapphire cover-glass specular reflection
            float pin = smoothstep(0.11, 0.02, length(c - float2(-0.24, 0.26) + V.xy * 0.18));
            float pin2 = smoothstep(0.07, 0.015, length(c - float2(0.16, -0.18) - V.xy * 0.12));
            extraGlow += float3(0.36, 0.48, 0.65) * pin * 0.42 + float3(0.12, 0.24, 0.36) * pin2 * 0.22;
            break;
        }
        case MAT_EARPIECE_MESH: {
            // Subtle dark acoustic grille tucked along the top black bezel.
            float mesh = sin(p.x * 2.6) * sin(p.y * 2.6);
            albedo = mix(float3(0.015, 0.015, 0.018), float3(0.055, 0.058, 0.064), saturate(mesh * 0.5 + 0.5));
            metalness = 0.2;
            roughness = 0.72;
            break;
        }
        case MAT_ISLAND_BODY: {
            // Pure obsidian Dynamic Island cutout matching iOS hardware glass.
            albedo = float3(0.002, 0.002, 0.003);
            metalness = 0.0;
            roughness = 0.08;
            break;
        }
        case MAT_FRONT_LENS: {
            // Subtle sapphire TrueDepth front camera lens inside Dynamic Island.
            float2 c = (in.uv - 0.5) * 2.0;
            float r = length(c);
            albedo = float3(0.004, 0.005, 0.009);
            metalness = 0.04;
            roughness = 0.045;
            float ring = smoothstep(0.84, 0.68, r) * smoothstep(0.36, 0.52, r);
            float3 optic = mix(float3(0.025, 0.075, 0.17), float3(0.09, 0.04, 0.16), saturate(c.x * 0.5 + 0.5));
            extraGlow += optic * ring * 0.30;
            float glint = smoothstep(0.20, 0.03, length(c - float2(-0.26, 0.26) + V.xy * 0.20));
            extraGlow += float3(0.20, 0.30, 0.46) * glint * 0.34;
            break;
        }
        case MAT_FLASH_DIFFUSER: {
            float r = length((in.uv - 0.5) * 2.0);
            albedo = mix(float3(0.92, 0.89, 0.80), float3(0.76, 0.72, 0.62), smoothstep(0.3, 0.95, r));
            metalness = 0.05;
            roughness = 0.32;
            break;
        }
        case MAT_LIDAR_SCANNER: {
            albedo = float3(0.018, 0.018, 0.022);
            metalness = 0.15;
            roughness = 0.12;
            break;
        }
    }

    // Keep Dynamic Island body crisp deep black at straight-on 0° (only tiny optical reflections when tilted).
    if (in.material == MAT_ISLAND_BODY) {
        float3 envRef = phone_studio_env(reflect(-V, N), 0.08, isDark);
        float fresnel = 0.035 * pow(1.0 - saturate(dot(N, V)), 4.0) * u.finish.y;
        float3 col = phone_srgb(phone_aces(albedo + envRef * fresnel));
        return float4(col, 1.0);
    }

    // Direct studio lights (key + left rim + right rim)
    float3 keyDir   = normalize(float3(-0.30, 0.65, 0.70));
    float3 keyCol   = isDark ? float3(1.15, 1.18, 1.25) : float3(1.35, 1.33, 1.30);
    float3 rimLDir  = normalize(float3(-0.92, 0.15, 0.36));
    float3 rimLCol  = isDark ? float3(0.95, 1.00, 1.12) : float3(0.85, 0.86, 0.88);
    float3 rimRDir  = normalize(float3(0.92, -0.10, 0.38));
    float3 rimRCol  = isDark ? float3(0.75, 0.78, 0.88) : float3(0.70, 0.70, 0.72);
    float3 backDir  = normalize(float3(0.32, 0.55, -0.77));
    float3 backCol  = isDark ? float3(1.05, 1.08, 1.15) : float3(1.25, 1.22, 1.18);

    float3 lighting = float3(0.0);
    lighting += phone_direct_light(N, V, keyDir,  keyCol,  albedo, metalness, roughness);
    lighting += phone_direct_light(N, V, rimLDir, rimLCol, albedo, metalness, roughness);
    lighting += phone_direct_light(N, V, rimRDir, rimRCol, albedo, metalness, roughness);
    lighting += phone_direct_light(N, V, backDir, backCol, albedo, metalness, roughness);

    // Image-based studio environment lighting (Karis GGX approximation).
    float NdotV = saturate(dot(N, V));
    float3 F0 = mix(float3(0.04), albedo, metalness);
    float3 F = F0 + (max(float3(1.0 - roughness), F0) - F0) * pow(1.0 - NdotV, 5.0);
    float3 kD = (1.0 - F) * (1.0 - metalness);

    float3 irradiance = phone_studio_env(N, 1.0, isDark);
    float3 R = reflect(-V, N);
    float3 prefiltered = phone_studio_env(R, roughness, isDark);
    // Karis split-sum fit
    float4 c0 = float4(-1.0, -0.0275, -0.572, 0.022);
    float4 c1 = float4(1.0, 0.0425, 1.04, -0.04);
    float4 rVec = roughness * c0 + c1;
    float a004 = min(rVec.x * rVec.x, exp2(-9.28 * NdotV)) * rVec.x + rVec.y;
    float2 envBRDF = float2(-1.04, 1.04) * a004 + rVec.zw;

    // Subtle grazing Fresnel rim on Black Titanium so dark chassis edges read crisply on dark stage.
    float envScale = isDark ? 0.92 : 0.82;
    lighting += (kD * albedo * irradiance + prefiltered * (F * envBRDF.x + envBRDF.y)) * envScale;
    lighting += extraGlow;

    // Gentle exposure + ACES tone map -> sRGB premultiplied alpha.
    float3 toned = phone_srgb(phone_aces(lighting * (isDark ? 1.08 : 0.98)));
    return float4(toned, 1.0);
}

// Subtle tilt-reactive Ceramic Shield cover-glass reflection (0 opacity at 0° head-on).
fragment float4 phone_glass_sheen_fragment(PhoneVertexOut in [[stage_in]],
                                           constant PhoneUniforms &u [[buffer(1)]]) {
    float tilt = u.finish.y;
    if (tilt <= 0.001) return float4(0.0);

    bool isDark = u.finish.x > 0.5;
    float3 N = phone_unit(in.worldNormal, float3(0.0, 0.0, 1.0));
    float3 V = phone_unit(u.camera.xyz - in.worldPos, float3(0.0, 0.0, 1.0));
    float NdotV = saturate(dot(N, V));

    // Broad diagonal studio reflection streak moving across the glass as the phone turns.
    float3 R = reflect(-V, N);
    float3 env = phone_studio_env(R, 0.06, isDark);
    float fresnel = 0.03 + 0.14 * pow(1.0 - NdotV, 3.2);
    float streak = smoothstep(0.35, 0.92, dot(R, normalize(float3(-0.35, 0.55, 0.75))));
    float alpha = saturate((fresnel + streak * 0.055) * tilt * (isDark ? 0.72 : 0.58));

    float3 rgb = phone_srgb(phone_aces(env * 0.65 + float3(0.25)));
    return float4(rgb * alpha, alpha);
}

// Analytical smooth grounded drop shadow behind the 3D phone chassis.
fragment float4 phone_shadow_fragment(ShadowVertexOut in [[stage_in]],
                                      constant PhoneUniforms &u [[buffer(1)]]) {
    float2 p = in.stagePos - u.shadowParams.xy;
    float2 halfBody = max(u.stage.zw, float2(1.0));
    float corner = min(u.shadowParams.z, min(halfBody.x, halfBody.y));
    float blur = max(u.shadowParams.w, 1.0);

    float sd = phone_sd_rounded_box(p, halfBody, corner);
    // Smooth two-lobe shadow: tight ambient contact + soft wide drop shadow.
    float tight = 1.0 - smoothstep(-blur * 0.20, blur * 0.55, sd);
    float wide  = 1.0 - smoothstep(-blur * 0.35, blur * 1.45, sd);
    float alpha = saturate((tight * 0.48 + wide * 0.52) * u.finish.z);
    // Premultiplied pure black shadow
    return float4(0.0, 0.0, 0.0, alpha);
}
