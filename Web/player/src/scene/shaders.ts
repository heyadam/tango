// The scene shaders in GLSL ES 3.00: Sources/PaperRender/Shaders/Scene.metal without rays
// (`scene_vertex`, `particle_vertex`, `scene_fragment`, `cloud_fragment`, the backdrop) and
// ScenePost.metal (bloom and toning), line for line where they can be.
//
// What differs from Metal, and why:
// - Every picture keeps row 0 at the top, as Metal's do: the vertex shaders turn y over
//   (`gl_Position.y = -clip.y`), so front faces wind the other way (`frontFace(CW)`), and
//   gl_FragCoord, dFdx and dFdy run as Metal's in.position, dfdx and dfdy do.
// - Metal's depth runs 0…1 and GL's −1…1: `z' = 2z − w` keeps the very same clipping, and
//   the depth buffer then holds Metal's depth, which the cloud march compares with.
// - A post pass reads nothing past its picture's edge (Metal's clampToZero) by masking.

const HEADER = `#version 300 es
precision highp float;
precision highp int;
precision highp sampler2D;
precision highp sampler3D;
#define M_PI_F 3.14159265358979
`;

const SCENE_UNIFORMS = `
uniform mat4 u_viewProjection;
uniform vec4 u_camera;
uniform vec4 u_lightDirection;
uniform vec4 u_lightColor;
uniform vec4 u_zenith;
uniform vec4 u_horizon;
uniform vec4 u_ground;
uniform vec4 u_lampDirection[3];
uniform vec4 u_lampColor[3];
uniform vec4 u_settings;
uniform vec4 u_glowPlace[4];
uniform vec4 u_glowColor[4];
uniform mat4 u_inverseViewProjection;
uniform vec4 u_environment;
`;

const OBJECT_UNIFORMS = `
uniform mat4 u_model;
uniform mat4 u_normalMatrix;
uniform vec4 u_color;
uniform vec4 u_material;
uniform vec4 u_emission;
uniform vec4 u_surface;
uniform vec4 u_volume;
uniform vec4 u_maps;
`;

const UNIT = `
vec3 scene_unit(vec3 v, vec3 fallback) {
    float squared = dot(v, v);
    return squared > 1e-12 ? v * inversesqrt(squared) : fallback;
}
`;

const vertex = (particles: boolean): string => `${HEADER}
${particles ? "#define PARTICLES 1" : ""}
${SCENE_UNIFORMS}
${OBJECT_UNIFORMS}
uniform vec3 u_posLow;
uniform vec3 u_posSize;
uniform vec2 u_uvLow;
uniform vec2 u_uvSize;
uniform vec4 u_spread;
uniform vec4 u_velocity;
uniform vec4 u_look;
uniform vec4 u_timing;
uniform mat4 u_part;
uniform mat4 u_partNormal;
layout(location = 0) in vec3 a_position;
layout(location = 1) in vec3 a_normal;
layout(location = 2) in vec2 a_uv;
out vec3 v_world;
out vec3 v_normal;
out vec2 v_uv;
${UNIT}
uint particle_hash(uint x) {
    x ^= x >> 16; x *= 0x7feb352du; x ^= x >> 15; x *= 0x846ca68bu; x ^= x >> 16;
    return x;
}
float particle_random(uint key, uint salt) {
    return float(particle_hash(key * 16u + salt) & 0xFFFFFFu) / 16777216.0;
}
void main() {
    vec3 position = u_posLow + a_position * u_posSize;
    vec2 uv = u_uvLow + a_uv * u_uvSize;
#ifdef PARTICLES
    uint key = uint(gl_InstanceID) * 7919u + uint(u_timing.y) * 104729u;
    vec3 start = vec3(particle_random(key, 1u), particle_random(key, 2u), particle_random(key, 3u));
    vec3 box = max(u_spread.xyz, vec3(1e-4));
    float time = u_timing.x;
    vec3 at = fract(start + u_velocity.xyz * time / box);
    float fade = 1.0;
    for (int axis = 0; axis < 3; axis++) {
        if (u_spread[axis] > 1e-4) {
            float edge = min(at[axis], 1.0 - at[axis]);
            fade = min(fade, smoothstep(0.0, abs(u_velocity[axis]) > 1e-6 ? 0.12 : 0.2, edge));
        }
    }
    vec3 place = (at - 0.5) * u_spread.xyz;
    if (u_look.w > 0.0) {
        float phase = particle_random(key, 4u) * 6.2831853;
        float rate = 0.6 + 0.8 * particle_random(key, 5u);
        place.x += u_look.w * sin(time * rate + phase);
        place.z += u_look.w * cos(time * rate * 0.8 + phase);
    }
    float size = u_look.x * (1.0 - u_look.y * particle_random(key, 6u)) * fade;
    float speed = length(u_velocity.xyz);
    vec3 up = speed > 1e-6 ? u_velocity.xyz / speed
        : scene_unit(vec3(particle_random(key, 7u), particle_random(key, 8u), particle_random(key, 9u)) - 0.5, vec3(0.0, 1.0, 0.0));
    vec3 side = normalize(cross(abs(up.y) < 0.99 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0), up));
    vec3 depth = cross(side, up);
    vec3 stretched = vec3(size, size * u_look.z, size);
    vec3 scaled = (u_part * vec4(position, 1.0)).xyz * stretched;
    vec3 local = side * scaled.x + up * scaled.y + depth * scaled.z + place;
    vec3 n = (u_partNormal * vec4(a_normal, 0.0)).xyz / max(stretched, vec3(1e-6));
    vec3 turned = side * n.x + up * n.y + depth * n.z;
    vec4 world = u_model * vec4(local, 1.0);
    v_normal = (u_normalMatrix * vec4(turned, 0.0)).xyz;
#else
    vec4 world = u_model * vec4(position, 1.0);
    v_normal = (u_normalMatrix * vec4(a_normal, 0.0)).xyz;
#endif
    vec4 clip = u_viewProjection * world;
    gl_Position = vec4(clip.x, -clip.y, 2.0 * clip.z - clip.w, clip.w);
    v_world = world.xyz;
    v_uv = uv;
}
`;

export const SCENE_VERTEX = vertex(false);
export const PARTICLE_VERTEX = vertex(true);

const SURROUNDINGS = `
uniform sampler2D u_radiance;
uniform sampler2D u_blurred;

vec2 scene_equirect(vec3 direction) {
    vec3 d = scene_unit(direction, vec3(0.0, 0.0, -1.0));
    float across = atan(d.x, -d.z) * (0.5 / M_PI_F) + 0.5;
    float down = acos(clamp(d.y, -1.0, 1.0)) / M_PI_F;
    return vec2(across, down);
}

vec3 scene_surroundings(vec3 direction, float roughness) {
    if (u_environment.x > 0.5) {
        float turn = u_environment.y;
        float c = cos(turn), s = sin(turn);
        vec3 d = vec3(c * direction.x + s * direction.z, direction.y, -s * direction.x + c * direction.z);
        vec2 at = scene_equirect(d);
        float step_ = clamp(roughness, 0.0, 1.0) * 5.0;
        vec3 light;
        if (step_ < 1.0) {
            vec3 sharp = textureLod(u_radiance, at, 0.0).rgb;
            vec3 soft = textureLod(u_blurred, at, 0.0).rgb;
            light = mix(sharp, soft, step_);
        } else {
            light = textureLod(u_blurred, at, step_ - 1.0).rgb;
        }
        return max(light, vec3(0.0)) * u_environment.z;
    }
    float up = direction.y;
    float soft = mix(0.02, 1.0, roughness);
    vec3 sky = mix(u_horizon.rgb, u_zenith.rgb, pow(clamp(up, 0.0, 1.0), mix(0.45, 1.0, roughness)));
    vec3 floor_ = mix(u_horizon.rgb, u_ground.rgb, pow(clamp(-up, 0.0, 1.0), mix(0.35, 1.0, roughness)));
    vec3 color = mix(floor_, sky, smoothstep(-soft, soft, up));
    if (u_zenith.w == 2.0) {
        // Angular distance squared keeps the solar disc round across the frame.
        float d = max(0.0, 2.0 - 2.0 * dot(direction, u_lightDirection.xyz));
        float width = 0.00019 + roughness * roughness;
        float disk = (1.0 - smoothstep(width * 0.8, width, d)) * 0.003 / width;
        float halo = 0.0025 / (0.0014 + d + roughness * roughness);
        color = mix(color, u_zenith.rgb, smoothstep(0.0, 0.34, up) * (1.0 - roughness));
        vec3 sun = u_lightColor.rgb * (disk + halo) * smoothstep(-0.06, 0.02, up);
        return (color + sun) * u_environment.z;
    }
    for (int index = 0; index < 3; index++) {
        float tight = max(u_lampDirection[index].w, 1.0);
        float wide = tight / (1.0 + tight * roughness * roughness * 0.5);
        float toward = dot(direction, u_lampDirection[index].xyz);
        float lobe = exp(wide * (toward - 1.0));
        if (u_zenith.w == 1.0 && roughness < 0.55 && toward > 0.0) {
            vec3 axis = u_lampDirection[index].xyz;
            vec3 right = normalize(cross(vec3(0.0, 1.0, 0.0), axis));
            vec2 q = abs(vec2(dot(direction, right), dot(direction, cross(axis, right))));
            vec2 size = index == 1 ? vec2(0.10, 0.42) : vec2(0.44, 0.16);
            float blur = 0.015 + roughness * 0.7;
            vec2 panel = 1.0 - smoothstep(size - blur, size + blur, q);
            lobe = mix(panel.x * panel.y, lobe, smoothstep(0.1, 0.55, roughness));
        }
        color += u_lampColor[index].rgb * (wide / tight) * lobe;
    }
    return color * u_environment.z;
}
`;

export const SCENE_FRAGMENT = `${HEADER}
${SCENE_UNIFORMS}
${OBJECT_UNIFORMS}
uniform sampler2D u_picture;
uniform sampler2D u_bumps;
uniform sampler2D u_arm;
in vec3 v_world;
in vec3 v_normal;
in vec2 v_uv;
out vec4 fragColor;
${UNIT}
${SURROUNDINGS}

float scene_hash3(vec3 p) {
    p = fract(p * 0.3183099 + 0.1);
    p *= 17.0;
    return fract(p.x * p.y * p.z * (p.x + p.y + p.z));
}

float scene_noise3(vec3 p) {
    vec3 i = floor(p), f = fract(p);
    vec3 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(mix(scene_hash3(i), scene_hash3(i + vec3(1, 0, 0)), u.x),
                   mix(scene_hash3(i + vec3(0, 1, 0)), scene_hash3(i + vec3(1, 1, 0)), u.x), u.y),
               mix(mix(scene_hash3(i + vec3(0, 0, 1)), scene_hash3(i + vec3(1, 0, 1)), u.x),
                   mix(scene_hash3(i + vec3(0, 1, 1)), scene_hash3(i + vec3(1, 1, 1)), u.x), u.y), u.z);
}

float scene_fluff(vec3 p) {
    return scene_noise3(p) * 0.55 + scene_noise3(p * 2.17 + 3.1) * 0.3 + scene_noise3(p * 4.63 + 7.7) * 0.15;
}

vec3 scene_glows(vec3 world, vec3 normal, float wrap) {
    vec3 sum = vec3(0.0);
    int count = int(u_settings.z);
    for (int index = 0; index < 4; index++) {
        if (index >= count) { break; }
        vec3 toward = u_glowPlace[index].xyz - world;
        float far = length(toward);
        float size = max(u_glowPlace[index].w, 0.001);
        float facing = (dot(normal, toward / max(far, 1e-4)) + wrap) / (1.0 + wrap);
        float reach = size * size / (far * far + size * size * 0.25);
        sum += u_glowColor[index].rgb * clamp(facing, 0.0, 1.0) * reach;
    }
    return sum;
}

void main() {
    vec3 normal = scene_unit(v_normal, vec3(0.0, 1.0, 0.0));
    if (!gl_FrontFacing) { normal = -normal; }
    vec2 uv = v_uv * u_maps.z;
    if (u_maps.x > 0.5) {
        vec3 dp1 = dFdx(v_world), dp2 = dFdy(v_world);
        vec2 duv1 = dFdx(uv), duv2 = dFdy(uv);
        vec3 dp2perp = cross(dp2, normal), dp1perp = cross(normal, dp1);
        vec3 t = dp2perp * duv1.x + dp1perp * duv2.x;
        vec3 b = dp2perp * duv1.y + dp1perp * duv2.y;
        float most = max(dot(t, t), dot(b, b));
        if (most > 1e-20) {
            float scale = inversesqrt(most);
            vec3 m = texture(u_bumps, uv).xyz * 2.0 - 1.0;
            normal = scene_unit(-t * scale * m.x + b * scale * m.y + normal * m.z, normal);
        }
    }
    vec3 toEye = u_camera.w < 0.5 ? -normalize(u_inverseViewProjection[2].xyz) : scene_unit(u_camera.xyz - v_world, normal);
    vec3 base = u_color.rgb * texture(u_picture, uv).rgb;
    float metalness = clamp(u_material.x, 0.0, 1.0);
    float roughness = clamp(u_material.y, 0.045, 1.0);
    float occlusion = 1.0;
    if (u_maps.y > 0.5) {
        vec3 packed = texture(u_arm, uv).rgb;
        uint from = uint(u_maps.w + 0.5);
        if ((from & 1u) != 0u) { roughness = clamp(packed.g, 0.045, 1.0); }
        if ((from & 2u) != 0u) { metalness = clamp(packed.b, 0.0, 1.0); }
        occlusion = packed.r;
    }
    vec3 mirror = mix(vec3(0.04), base, metalness);
    vec3 matte = base * (1.0 - metalness);
    float facing = max(dot(normal, toEye), 1e-4);
    float opacity = clamp(u_material.z, 0.0, 1.0);
    float transmission = clamp(u_material.w, 0.0, 1.0);
    float softness = clamp(u_surface.y, 0.0, 1.0);
    float fluff = softness > 0.0 ? scene_fluff((v_world - u_model[3].xyz) * 3.2) : 0.5;

    vec3 toLight = scene_unit(u_lightDirection.xyz, vec3(0.0, 1.0, 0.0));
    float lit = clamp(dot(normal, toLight), 0.0, 1.0);
    float wrap = softness * 0.85;
    float wrapped = clamp((dot(normal, toLight) + wrap) / (1.0 + wrap), 0.0, 1.0);
    float shade = 1.0;
    float open_ = 1.0;
    vec3 seen = scene_surroundings(reflect(-toEye, normal), roughness);

    vec3 directMatte = vec3(0.0), directShine = vec3(0.0), lining = vec3(0.0);
    if (lit > 0.0) {
        vec3 half_ = scene_unit(toEye + toLight, normal);
        float a = roughness * roughness, a2 = a * a;
        float nh = clamp(dot(normal, half_), 0.0, 1.0);
        float spread = nh * nh * (a2 - 1.0) + 1.0;
        float distribution = a2 / (M_PI_F * spread * spread);
        float visible = 0.5 / (lit * sqrt(facing * facing * (1.0 - a2) + a2) + facing * sqrt(lit * lit * (1.0 - a2) + a2));
        vec3 fresnel = mirror + (1.0 - mirror) * pow(1.0 - clamp(dot(toEye, half_), 0.0, 1.0), 5.0);
        directMatte = matte / M_PI_F * u_lightColor.rgb * lit * shade;
        directShine = distribution * visible * fresnel * u_lightColor.rgb * lit * shade * (1.0 - softness);
    }
    if (softness > 0.0) {
        directMatte = matte / M_PI_F * u_lightColor.rgb * mix(lit * shade, wrapped * mix(shade, 1.0, 0.45), softness);
        float behind = pow(clamp(dot(-toEye, toLight), 0.0, 1.0), 3.0);
        float rim = pow(1.0 - facing, 2.0);
        lining = base * u_lightColor.rgb * behind * rim * softness * 0.9 * (0.6 + 0.8 * fluff);
        open_ = mix(open_, 1.0, softness * 0.7);
    }

    vec4 fit = roughness * vec4(-1.0, -0.0275, -0.572, 0.022) + vec4(1.0, 0.0425, 1.04, -0.04);
    float bend = min(fit.x * fit.x, exp2(-9.28 * facing)) * fit.x + fit.y;
    vec2 weigh = vec2(-1.04, 1.04) * bend + fit.zw;
    open_ *= occlusion;
    vec3 gathered = scene_surroundings(normal, 1.0) * matte * open_;
    vec3 mirrored = seen * (mirror * weigh.x + weigh.y) * mix(1.0, open_, roughness);

    vec3 glowing = matte * scene_glows(v_world, normal, wrap);
    if (softness > 0.0) {
        float vary = mix(1.0, 0.82 + 0.36 * fluff, softness);
        directMatte *= vary;
        gathered *= vary;
        float edge = softness * 0.55 * (0.55 + 0.9 * fluff);
        opacity *= smoothstep(0.0, max(edge, 1e-3), facing - edge * 0.15);
    }
    float cover = opacity * (1.0 - transmission);
    vec3 color = (directMatte + gathered + glowing) * cover + (directShine + mirrored + u_emission.rgb) * opacity;
    color += lining * clamp(u_material.z, 0.0, 1.0);
    cover = clamp(cover + max(lining.r, max(lining.g, lining.b)) * 0.6 * clamp(u_material.z, 0.0, 1.0), 0.0, 1.0);
    // Without rays nothing is found through a clear thing: what it lets through adds no light.
    fragColor = vec4(color * u_settings.x, cover);
}
`;

export const CLOUD_FRAGMENT = `${HEADER}
${SCENE_UNIFORMS}
${OBJECT_UNIFORMS}
uniform sampler2D u_solidDepth;
uniform sampler3D u_noise;
uniform int u_steps;
in vec3 v_world;
in vec3 v_normal;
in vec2 v_uv;
out vec4 fragColor;
${UNIT}
${SURROUNDINGS}

const vec3 LOBES[5] = vec3[5](vec3(-0.2, -0.05, 0.03), vec3(-0.04, 0.08, -0.03), vec3(0.13, 0.13, 0.02),
                              vec3(0.29, -0.04, 0.0), vec3(0.03, -0.02, 0.17));
const float SIZES[5] = float[5](0.16, 0.2, 0.19, 0.13, 0.14);

float cloud_sdf(vec3 p) {
    vec3 b = p - vec3(0.0, -0.19, 0.0);
    vec3 a = vec3(-0.27, 0.0, 0.0), c = vec3(0.27, 0.0, 0.0);
    float h = clamp(dot(b - a, c - a) / dot(c - a, c - a), 0.0, 1.0);
    float d = length((b - (a + (c - a) * h)) * vec3(1.0, 1.15, 1.0)) - 0.15;
    for (int index = 0; index < 5; index++) {
        float e = length(p - LOBES[index]) - SIZES[index];
        float k = 0.06;
        float m = clamp(0.5 + 0.5 * (e - d) / k, 0.0, 1.0);
        d = mix(e, d, m) - k * m * (1.0 - m);
    }
    return max(d, -(p.y + 0.3) * 1.5);
}

float cloud_density(vec3 p, bool detail) {
    float coverage = u_volume.y, fluffiness = u_volume.z, drift = u_volume.w, seed = u_surface.z;
    float inside = -cloud_sdf(p) + (coverage - 0.5) * 0.22;
    float shape = clamp(inside * 5.5 + 0.35, 0.0, 1.0);
    if (shape <= 0.0) { return 0.0; }
    vec3 moved = vec3(drift, drift * 0.12, seed * 0.37);
    float low = clamp((texture(u_noise, p * 2.3 + moved).r - 0.55) / 0.35, 0.0, 1.0);
    float wear = (1.0 - low) * mix(0.45, 0.9, fluffiness);
    float d = clamp((shape - wear) / max(1.0 - wear, 0.05), 0.0, 1.0);
    if (detail && d > 0.0 && d < 0.95) {
        vec4 fine = texture(u_noise, p * 4.6 + moved * 1.6 + vec3(0.0, -drift * 0.25, 0.0));
        float wisps = clamp((fine.g * 0.6 + fine.b * 0.3 + fine.a * 0.1 - 0.45) / 0.4, 0.0, 1.0);
        float below = clamp(0.45 - (p.y + 0.5) * 1.4, 0.0, 1.0);
        wisps = mix(wisps, 1.0 - wisps, below);
        d = clamp(d - wisps * (1.0 - d) * mix(0.2, 0.6, fluffiness), 0.0, 1.0);
    }
    return d * smoothstep(0.0, 0.16, clamp(p.y + 0.5, 0.0, 1.0));
}

float cloud_phase(float cosine, float g) {
    float g2 = g * g;
    return (1.0 - g2) / (4.0 * M_PI_F * pow(max(1.0 + g2 - 2.0 * g * cosine, 1e-4), 1.5));
}

uint cloud_hash(uint x) {
    x ^= x >> 16; x *= 0x7feb352du; x ^= x >> 15; x *= 0x846ca68bu; x ^= x >> 16;
    return x;
}

void main() {
    mat4 toBox = transpose(u_normalMatrix);
    vec3 rayOrigin = u_camera.xyz;
    if (u_camera.w < 0.5) {
        vec3 forward = normalize(u_inverseViewProjection[2].xyz);
        rayOrigin = v_world - forward * dot(v_world - rayOrigin, forward);
    }
    vec3 eye = (toBox * vec4(rayOrigin, 1.0)).xyz;
    vec3 entry = (toBox * vec4(v_world, 1.0)).xyz;
    vec3 way = scene_unit(entry - eye, vec3(0.0, 0.0, -1.0));
    vec3 tiny = vec3(way.x < 0.0 ? -1e-6 : 1e-6, way.y < 0.0 ? -1e-6 : 1e-6, way.z < 0.0 ? -1e-6 : 1e-6);
    vec3 inverse_ = 1.0 / mix(way, tiny, lessThan(abs(way), vec3(1e-6)));
    vec3 near = (-0.5 - eye) * inverse_, far = (0.5 - eye) * inverse_;
    vec3 lowest = min(near, far), highest = max(near, far);
    float enter = max(max(max(lowest.x, lowest.y), lowest.z), 0.0);
    float leave = min(min(highest.x, highest.y), highest.z);
    if (leave <= enter) { discard; }
    float stop = texelFetch(u_solidDepth, ivec2(gl_FragCoord.xy), 0).r;

    int steps = u_steps;
    float step_ = (leave - enter) / float(steps);
    float jitter = float(cloud_hash(uint(gl_FragCoord.x) * 1973u + uint(gl_FragCoord.y) * 9277u) & 0xFFFFu) / 65536.0;
    vec3 worldWay = (u_model * vec4(way, 0.0)).xyz;
    float worldStep = length(worldWay) * step_;
    vec3 toLight = scene_unit(u_lightDirection.xyz, vec3(0.0, 1.0, 0.0));
    vec3 lightWay = scene_unit((toBox * vec4(toLight, 0.0)).xyz, vec3(0.0, 1.0, 0.0));
    float lightStep = 0.035;
    float lightWorld = length((u_model * vec4(lightWay, 0.0)).xyz) * lightStep;
    float cosine = dot(scene_unit(worldWay, vec3(0.0, 0.0, -1.0)), toLight);
    float phase = mix(cloud_phase(cosine, 0.65), cloud_phase(cosine, -0.2), 0.35);
    float sigma = 22.0 * max(u_volume.x, 0.0);
    vec3 sky = scene_surroundings(vec3(0.0, 1.0, 0.0), 1.0);
    vec3 ground = scene_surroundings(vec3(0.0, -1.0, 0.0), 1.0);
    vec3 albedo = u_color.rgb;

    float through = 1.0;
    vec3 light = vec3(0.0);
    int index = 0;
    while (index < steps) {
        float t = enter + (float(index) + jitter) * step_;
        vec3 p = eye + way * t;
        vec4 world = u_model * vec4(p, 1.0);
        vec4 clip = u_viewProjection * world;
        if (clip.z / clip.w > stop) { break; }
        float away = cloud_sdf(p) - (0.064 + (u_volume.y - 0.5) * 0.22);
        if (away > 0.0) {
            index += int(min(away / (1.15 * max(step_, 1e-5)), float(steps)));
            index += 1;
            continue;
        }
        float d = cloud_density(p, true);
        if (d <= 0.001) { index += 1; continue; }
        float toward = 0.0, reach = 0.0;
        for (int hop = 1; hop <= 6; hop++) {
            float length_ = lightStep * float(hop);
            reach += length_;
            toward += cloud_density(p + lightWay * reach, false) * length_;
        }
        float reaching = exp(-sigma * toward * lightWorld / lightStep);
        float powder = 1.0 - exp(-sigma * d * 0.25);
        vec3 sun = u_lightColor.rgb * reaching * phase * mix(1.0, powder * 2.0, 0.5) * 7.0;
        float height = clamp(p.y + 0.5, 0.0, 1.0);
        float depthIn = clamp(-cloud_sdf(p) * 5.0, 0.0, 1.0);
        vec3 ambient = mix(mix(ground, sky, 0.65) * 0.22, sky * 0.8, smoothstep(0.1, 0.95, height)) * (1.0 - 0.65 * depthIn);
        vec3 glow = vec3(0.0);
        int count = int(u_settings.z);
        for (int g = 0; g < 4; g++) {
            if (g >= count) { break; }
            vec3 to = u_glowPlace[g].xyz - world.xyz;
            float size = max(u_glowPlace[g].w, 0.001);
            glow += u_glowColor[g].rgb * size * size / (dot(to, to) + size * size * 0.25);
        }
        vec3 lit = (sun + ambient + glow) * albedo + u_emission.rgb;
        float passing = exp(-sigma * d * worldStep);
        light += through * lit * (1.0 - passing);
        through *= passing;
        if (through < 0.01) { through = 0.0; break; }
        index += 1;
    }
    fragColor = vec4(light * u_settings.x, 1.0 - through) * clamp(u_material.z, 0.0, 1.0);
}
`;

export const BACKDROP_VERTEX = `${HEADER}
out vec2 v_clip;
void main() {
    vec2 corner = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2)) * 2.0 - 1.0;
    v_clip = corner;
    gl_Position = vec4(corner.x, -corner.y, 1.0, 1.0);
}
`;

export const BACKDROP_FRAGMENT = `${HEADER}
${SCENE_UNIFORMS}
in vec2 v_clip;
out vec4 fragColor;
${UNIT}
${SURROUNDINGS}
void main() {
    vec4 far = u_inverseViewProjection * vec4(v_clip, 1.0, 1.0);
    vec3 way = scene_unit(far.xyz / max(abs(far.w), 1e-6) * sign(far.w) - u_camera.xyz, vec3(0.0, 0.0, -1.0));
    vec3 background = scene_surroundings(way, 0.0);
    if (u_zenith.w == 1.0 && u_environment.x < 0.5) {
        // A seamless sweep behind the subject keeps the panels out of shot.
        vec2 delta = v_clip - vec2(-0.42, 0.35);
        background = (vec3(0.009, 0.014, 0.029) + vec3(0.07, 0.102, 0.16) * exp(-1.45 * dot(delta, delta))) * u_environment.z;
    }
    fragColor = vec4(background * u_settings.x, 1.0);
}
`;

// MARK: After the scene

export const POST_VERTEX = `${HEADER}
out vec2 v_uv;
void main() {
    vec2 corner = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2));
    gl_Position = vec4(corner * 2.0 - 1.0, 0.0, 1.0);
    v_uv = corner;
}
`;

const POST_COMMON = `${HEADER}
uniform vec2 u_step;
uniform float u_bloom;
uniform float u_threshold;
in vec2 v_uv;
out vec4 fragColor;
vec4 pick(sampler2D t, vec2 uv) {
    vec2 inside = step(vec2(0.0), uv) * step(uv, vec2(1.0));
    return texture(t, uv) * inside.x * inside.y;
}
`;

export const POST_BRIGHT = `${POST_COMMON}
uniform sampler2D u_light;
void main() {
    vec3 sum = vec3(0.0);
    for (int x = -1; x <= 1; x += 2) {
        for (int y = -1; y <= 1; y += 2) {
            vec3 c = pick(u_light, v_uv + vec2(float(x), float(y)) * u_step).rgb;
            float most = max(c.r, max(c.g, c.b));
            sum += c * max(most - u_threshold, 0.0) / max(most, 1e-4);
        }
    }
    fragColor = vec4(sum * 0.25, 0.0);
}
`;

export const POST_BLUR = `${POST_COMMON}
uniform sampler2D u_light;
const float OFFSETS[4] = float[4](0.0, 1.4117647, 3.2941176, 5.1764706);
const float WEIGHTS[4] = float[4](0.1964825502, 0.2969069647, 0.0944703979, 0.0103813624);
void main() {
    vec3 sum = pick(u_light, v_uv).rgb * WEIGHTS[0];
    for (int index = 1; index < 4; index++) {
        sum += pick(u_light, v_uv + u_step * OFFSETS[index]).rgb * WEIGHTS[index];
        sum += pick(u_light, v_uv - u_step * OFFSETS[index]).rgb * WEIGHTS[index];
    }
    fragColor = vec4(sum, 0.0);
}
`;

export const POST_TONE = `${POST_COMMON}
uniform sampler2D u_light;
uniform sampler2D u_near;
uniform sampler2D u_wide;
vec3 post_curve(vec3 color) {
    color = clamp((color * (2.51 * color + 0.03)) / (color * (2.43 * color + 0.59) + 0.14), 0.0, 1.0);
    vec3 low = color * 12.92;
    vec3 high = 1.055 * pow(color, vec3(1.0 / 2.4)) - 0.055;
    return mix(low, high, step(vec3(0.0031308), color));
}
void main() {
    vec4 drawn = pick(u_light, v_uv);
    float cover = clamp(drawn.a, 0.0, 1.0);
    vec3 own = cover > 0.0 ? drawn.rgb / cover : vec3(0.0);
    vec3 glow = (pick(u_near, v_uv).rgb * 0.6 + pick(u_wide, v_uv).rgb * 0.4) * u_bloom;
    vec3 inside = post_curve(own + glow);
    vec3 outside = post_curve(glow);
    float spill = clamp(max(outside.r, max(outside.g, outside.b)), 0.0, 1.0);
    fragColor = vec4(inside * cover + outside * (1.0 - cover), cover + spill * (1.0 - cover));
}
`;
