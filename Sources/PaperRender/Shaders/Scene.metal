// The scene pass: every object's vertices, its shading (Cook-Torrance with GGX, the
// surroundings, glows, soft things), clouds and their noise, and emitters.
//
// Compiled when Tango is built, into PaperRender's default.metallib (SwiftPM and Xcode
// both compile a target's .metal files), so a mistake here fails the build. This file is
// the library without rays; SceneTraced.metal includes it with TANGO_TRACED 1, which
// adds only `scene_fragment_traced`: the same fragment shader, tracing shadows, mirrors
// and the shade where things meet. The two share every other function by name.
#ifndef TANGO_TRACED
#define TANGO_TRACED 0
#endif
#ifndef TANGO_CUTOUT
#define TANGO_CUTOUT 0
#endif
#ifndef TANGO_FINISH
#define TANGO_FINISH (!TANGO_TRACED)
#endif
#ifndef TANGO_REFLECTIONS
#define TANGO_REFLECTIONS 0
#endif
#ifndef TANGO_DEBUG
#define TANGO_DEBUG 0
#endif
#if TANGO_DEBUG && TANGO_TRACED
#define SCENE_FRAGMENT scene_debug_traced
#elif TANGO_DEBUG
#define SCENE_FRAGMENT scene_debug
#elif TANGO_REFLECTIONS
#define SCENE_FRAGMENT scene_fragment_reflections_traced
#elif TANGO_TRACED && TANGO_FINISH
#define SCENE_FRAGMENT scene_fragment_finish_traced
#elif TANGO_CUTOUT
#define SCENE_FRAGMENT scene_fragment_cutout
#elif TANGO_TRACED
#define SCENE_FRAGMENT scene_fragment_traced
#else
#define SCENE_FRAGMENT scene_fragment
#endif

#include "SceneLights.h"

struct ObjectUniforms {
    float4x4 model;
    float4x4 normal;
    float4 color;
    float4 material;   // metalness, roughness, opacity, transmission
    float4 emission;
    float4 surface;    // index of refraction, softness, seed
    float4 volume;     // a cloud's density, coverage, fluffiness, drift
    // x: 1 with a normal map, y: 1 with an ARM map, z: normal strength,
    // w: 1 when the ARM map gives the roughness, + 2 when it gives the metalness.
    float4 maps;
    float4 finish; // clearcoat, coat roughness, sheen, anisotropy
    float4 detail; // alpha threshold, relief, grid spacing
    float4 uv;
    float4 grain; // finish, detail scale, box edges, scattering strength
    float4 wear; // scratches, fingerprints, edge wear, optical thickness
    float4 scatter; // linear scattering color, procedural grain strength
};

struct SceneVertexIn {
    float3 position [[attribute(0)]];
    float3 normal [[attribute(1)]];
    float2 uv [[attribute(2)]];
};

struct SceneVertex {
    float4 position [[position]];
    float3 world;
    float3 normal;
    float2 uv;
};

#if TANGO_TRACED && TANGO_FINISH && !TANGO_DEBUG
constant bool movingInteractive [[function_constant(1)]];
#else
constant bool movingInteractive = false;
#endif

#if TANGO_FINISH
static float scene_noise3(float3 p);
#include "SceneMaterials.h"
#if TANGO_CUTOUT
constant bool useDetail = true;
#else
constant bool useDetail [[function_constant(0)]];
#endif
#endif

#if !TANGO_TRACED && !TANGO_CUTOUT
constexpr sampler fieldSampler(filter::linear, address::clamp_to_edge);
static float elevation(texture2d<float> field, float2 uv, float relief) {
    return field.sample(fieldSampler, uv, level(0)).r * relief;
}

// Use three projections for boulders. Sampling by position keeps both
// sides of the sphere seam and all vertices at a pole coincident.
static float rock_height(texture2d<float> field, float3 p, float relief) {
    float3 w = p * p;
    w *= w;
    w /= max(dot(w, float3(1)), 1e-8);
    float3 uv = p + 0.5;
    return dot(w, float3(elevation(field, uv.yz, relief), elevation(field, uv.zx, relief),
                         elevation(field, uv.xy, relief)));
}

vertex SceneVertex scene_vertex(SceneVertexIn in [[stage_in]],
                                constant SceneUniforms &scene [[buffer(1)]],
                                constant ObjectUniforms &object [[buffer(2)]],
                                texture2d<float> field [[texture(0)]]) {
    SceneVertex out;
    float3 p = in.position, n = in.normal;
    float relief = object.detail.y;
    if (relief != 0.0 && object.detail.w == 1.0) {
        float3 axis = abs(n.y) > 0.95 ? float3(1,0,0) : float3(0,1,0);
        float3 u = normalize(cross(axis, n)), v = cross(n, u);
        float h = rock_height(field, p, relief);
        float step = 0.006;
        float du = rock_height(field, p + step * u, relief) - rock_height(field, p - step * u, relief);
        float dv = rock_height(field, p + step * v, relief) - rock_height(field, p - step * v, relief);
        p += n * max(-0.499, h);
        n = scene_unit(n * (2.0 * step * max(0.002, 1.0 + 2.0 * h)) - u * du - v * dv, n);
    } else if (relief != 0.0 && object.detail.w == 2.0) {
        p += scene_unit(n, float3(0,1,0)) * elevation(field, in.uv, relief);
    } else if (relief != 0.0) {
        float step = object.detail.z;
        float2 dx = float2(step, 0), dz = dx.yx;
        p.y += elevation(field, in.uv, relief);
        n = float3(elevation(field, in.uv - dx, relief) - elevation(field, in.uv + dx, relief),
                   2.0 * step, elevation(field, in.uv - dz, relief) - elevation(field, in.uv + dz, relief));
    }
    float4 world = object.model * float4(p, 1.0);
    out.position = scene.viewProjection * world;
    out.world = world.xyz;
    out.normal = (object.normal * float4(n, 0.0)).xyz;
    out.uv = in.uv;
    return out;
}
#endif

struct ParticleUniforms {
    float4 spread;
    float4 velocity;
    float4 look;     // size, size range, stretch, sway
    float4 timing;   // time, seed, placement mode, flat card
    float4x4 part;        // the mesh to the particle
    float4x4 partNormal;  // the same for normals
};

// A number from 0 to 1 for each copy and each use, the same every time.
static uint particle_hash(uint x) {
    x ^= x >> 16; x *= 0x7feb352du; x ^= x >> 15; x *= 0x846ca68bu; x ^= x >> 16;
    return x;
}

static float particle_random(uint key, uint salt) {
    return float(particle_hash(key * 16u + salt) & 0xFFFFFFu) / 16777216.0;
}

// One copy of an emitter's particle: placed by chance in the box, moved by velocity times
// time and wrapped round inside it, shrunk near where it enters and leaves, turned to
// point along its way and stretched along it.
#if !TANGO_TRACED && !TANGO_CUTOUT
vertex SceneVertex particle_vertex(SceneVertexIn in [[stage_in]], uint id [[instance_id]],
                                   constant SceneUniforms &scene [[buffer(1)]],
                                   constant ObjectUniforms &object [[buffer(2)]],
                                   constant ParticleUniforms &particles [[buffer(3)]],
                                   texture2d<float> field [[texture(0)]], texture2d<float> mask [[texture(1)]]) {
    uint key = id * 7919u + uint(particles.timing.y) * 104729u;
    float3 start = float3(particle_random(key, 1u), particle_random(key, 2u), particle_random(key, 3u));
    float3 box = max(particles.spread.xyz, float3(1e-4));
    float time = particles.timing.x;
    if (particles.timing.z > 0.5) {
        // A stable distribution over the same coordinates as a displaced plane.
        // Reject entire instances. Varying the mask never moves surviving copies.
        if (particle_random(key, 10u) >= mask.sample(fieldSampler, start.xz, level(0)).r) {
            return {float4(2,2,2,1), float3(0), float3(0,1,0), float2(0)};
        }
        float3 anchor = float3(start.x - 0.5, 0, start.z - 0.5) * particles.spread.xyz;
        anchor.y = elevation(field, start.xz, object.detail.y);
        float size = particles.look.x * (1.0 - particles.look.y * particle_random(key, 6u));
        float3 scale = float3(size, size * particles.look.z, size);
        float3 p = (particles.part * float4(in.position, 1)).xyz;
        float3 n = (particles.partNormal * float4(in.normal, 0)).xyz;
        // The built-in plane lies in XZ. Stand it upright with UV top at the tip.
        if (particles.timing.w > 0.5) { p = float3(p.x, -p.z, p.y); n = float3(0,0,1); }
        float h = saturate(p.y + 0.5);
        p.y += 0.5;
        p *= scale;
        n /= max(scale, float3(1e-6));
        float turn = particle_random(key, 7u) * 6.2831853;
        float3 front = float3(sin(turn), 0, cos(turn));
        if (particles.timing.z > 1.5) {
            float3 eye = scene.camera.xyz - (object.model * float4(anchor, 1)).xyz;
            front = scene_unit((transpose(object.normal) * float4(eye, 0)).xyz * float3(1,0,1), float3(0,0,1));
        }
        float3 right = float3(front.z, 0, -front.x);
        float3 up = float3(0,1,0);
        float3 local = anchor + right * p.x + up * p.y + front * p.z;
        float gust = sin(time * 1.6 + dot(anchor.xz, float2(0.63, 0.35))) + 0.32 * sin(time * 3.1 + turn);
        local.x += particles.look.w * h * h * gust;
        float4 world = object.model * float4(local, 1);
        float3 normal = (object.normal * float4(right * n.x + up * n.y + front * n.z, 0)).xyz;
        return {scene.viewProjection * world, world.xyz, normal, in.uv};
    }
    float3 at = fract(start + particles.velocity.xyz * time / box);
    // Shrunk near every face of the box, so it has no hard edge: most near where copies
    // enter and leave, along the way they move, so wrapping round never pops.
    float fade = 1.0;
    for (int axis = 0; axis < 3; axis++) {
        if (particles.spread[axis] > 1e-4) {
            float edge = min(at[axis], 1.0 - at[axis]);
            fade = min(fade, smoothstep(0.0, abs(particles.velocity[axis]) > 1e-6 ? 0.12 : 0.2, edge));
        }
    }
    float3 place = (at - 0.5) * particles.spread.xyz;
    if (particles.look.w > 0.0) {
        float phase = particle_random(key, 4u) * 6.2831853;
        float rate = 0.6 + 0.8 * particle_random(key, 5u);
        place.x += particles.look.w * sin(time * rate + phase);
        place.z += particles.look.w * cos(time * rate * 0.8 + phase);
    }
    float size = particles.look.x * (1.0 - particles.look.y * particle_random(key, 6u)) * fade;
    float speed = length(particles.velocity.xyz);
    float3 up = speed > 1e-6 ? particles.velocity.xyz / speed
        : scene_unit(float3(particle_random(key, 7u), particle_random(key, 8u), particle_random(key, 9u)) - 0.5, float3(0.0, 1.0, 0.0));
    float3 side = normalize(cross(abs(up.y) < 0.99 ? float3(0.0, 1.0, 0.0) : float3(1.0, 0.0, 0.0), up));
    float3 depth = cross(side, up);
    float3 stretched = float3(size, size * particles.look.z, size);
    float3 scaled = (particles.part * float4(in.position, 1.0)).xyz * stretched;
    float3 local = side * scaled.x + up * scaled.y + depth * scaled.z + place;
    float3 n = (particles.partNormal * float4(in.normal, 0.0)).xyz / max(stretched, float3(1e-6));
    float3 turned = side * n.x + up * n.y + depth * n.z;
    SceneVertex out;
    float4 world = object.model * float4(local, 1.0);
    out.position = scene.viewProjection * world;
    out.world = world.xyz;
    out.normal = (object.normal * float4(turned, 0.0)).xyz;
    out.uv = in.uv;
    return out;
}
#endif

#if !TANGO_TRACED && !TANGO_CUTOUT
// Opaque casters only need depth. Keep their matrix array independent
// of the full material block and omit the fragment stage entirely.
vertex float4 solid_shadow_vertex(SceneVertexIn in [[stage_in]], uint id [[instance_id]],
                                  constant SceneUniforms &scene [[buffer(1)]],
                                  constant float4x4 *models [[buffer(2)]]) {
    return scene.viewProjection * (models[id] * float4(in.position, 1.0));
}

fragment void shadow_fragment(SceneVertex in [[stage_in]], constant ObjectUniforms &object [[buffer(2)]],
                              texture2d<float> picture [[texture(0)]], sampler pick [[sampler(0)]]) {
    if (object.detail.x > 0.0 && picture.sample(pick, in.uv * object.uv.xy + object.uv.zw).a < object.detail.x) {
        discard_fragment();
    }
}

struct BackdropVertex {
    float4 position [[position]];
    float2 clip;
};

// The surroundings behind everything: one triangle over the view, at the far plane.
vertex BackdropVertex scene_backdrop_vertex(uint index [[vertex_id]]) {
    float2 corner = float2((index << 1) & 2, index & 2) * 2.0 - 1.0;
    BackdropVertex out;
    out.position = float4(corner, 1.0, 1.0);
    out.clip = corner;
    return out;
}

fragment float4 scene_backdrop(BackdropVertex in [[stage_in]], constant SceneUniforms &scene [[buffer(1)]], constant LocalLight *lights [[buffer(6)]],
                                depth2d<float> shadows [[texture(8)]], SCENE_ENVIRONMENT) {
    float4 far = scene.inverseViewProjection * float4(in.clip, 1.0, 1.0);
    float3 way = scene_unit(far.xyz / max(abs(far.w), 1e-6) * sign(far.w) - scene.camera.xyz, float3(0.0, 0.0, -1.0));
    float3 background = scene_surroundings(scene, SCENE_ENV, way, 0.0);
    if (scene.zenith.w == 1.0 && scene.environment.x < 0.5) {
        // A seamless sweep behind the subject keeps the panels out of shot.
        float2 delta = in.clip - float2(-0.42, 0.35);
        background = (float3(0.009, 0.014, 0.029) + float3(0.07, 0.102, 0.16) * exp(-1.45 * dot(delta, delta))) * scene.environment.z;
    }
    return float4((background + light_haze(scene, lights, way, 2000) + sun_beams(scene, shadows, way, 2000, in.position.xy)) * scene.settings.x, 1.0);
}

// Blurs an HDRI as a surface of a roughness gathers it (GGX, the normal and the eye along
// the way out), each sample read from a mip as wide as the share of the sphere it stands
// for, so a few dozen samples do the work of thousands without speckle. Writes one level
// of the blurred picture; settings: roughness, the source's width, its last mip.
static float environment_radical(uint bits) {
    bits = (bits << 16u) | (bits >> 16u);
    bits = ((bits & 0x55555555u) << 1u) | ((bits & 0xAAAAAAAAu) >> 1u);
    bits = ((bits & 0x33333333u) << 2u) | ((bits & 0xCCCCCCCCu) >> 2u);
    bits = ((bits & 0x0F0F0F0Fu) << 4u) | ((bits & 0xF0F0F0F0u) >> 4u);
    bits = ((bits & 0x00FF00FFu) << 8u) | ((bits & 0xFF00FF00u) >> 8u);
    return float(bits) * 2.3283064365386963e-10;
}

kernel void environment_prefilter(texture2d<float> source [[texture(0)]],
                                  texture2d<float, access::write> out [[texture(1)]],
                                  constant float4 &settings [[buffer(0)]],
                                  uint2 id [[thread_position_in_grid]]) {
    if (id.x >= out.get_width() || id.y >= out.get_height()) { return; }
    constexpr sampler pick(filter::linear, mip_filter::linear, s_address::repeat, t_address::clamp_to_edge);
    float2 at = (float2(id) + 0.5) / float2(out.get_width(), out.get_height());
    float across = (at.x - 0.5) * 2.0 * M_PI_F, down = at.y * M_PI_F;
    float3 n = float3(sin(down) * sin(across), cos(down), -sin(down) * cos(across));
    float3 up = abs(n.y) < 0.999 ? float3(0.0, 1.0, 0.0) : float3(1.0, 0.0, 0.0);
    float3 x = normalize(cross(up, n)), y = cross(n, x);
    float roughness = max(settings.x, 0.02);
    float a = roughness * roughness, a2 = a * a;
    float texel = 4.0 * M_PI_F / (settings.y * settings.y * 0.5);
    float3 sum = float3(0.0);
    float weight = 0.0;
    const uint count = 96u;
    for (uint index = 0u; index < count; index++) {
        float2 xi = float2(float(index) / float(count), environment_radical(index));
        float phi = 2.0 * M_PI_F * xi.x;
        float cosTheta = sqrt((1.0 - xi.y) / (1.0 + (a2 - 1.0) * xi.y));
        float sinTheta = sqrt(1.0 - cosTheta * cosTheta);
        float3 h = x * (sinTheta * cos(phi)) + y * (sinTheta * sin(phi)) + n * cosTheta;
        float3 l = 2.0 * dot(n, h) * h - n;
        float nl = dot(n, l);
        if (nl <= 0.0) { continue; }
        float nh = saturate(dot(n, h));
        float spread = nh * nh * (a2 - 1.0) + 1.0;
        float pdf = a2 / (M_PI_F * spread * spread) * 0.25;
        float share = 1.0 / (float(count) * pdf + 1e-4);
        float lod = clamp(0.5 * log2(share / texel) + 1.0, 0.0, settings.z);
        sum += source.sample(pick, scene_equirect(l), level(lod)).rgb * nl;
        weight += nl;
    }
    out.write(float4(weight > 0.0 ? sum / weight : float3(0.0), 1.0), id);
}
#endif

#if TANGO_TRACED
using namespace raytracing;

// The same packed 32-byte vertices the raster pass reads.
struct TracedVertex {
    packed_float3 position;
    packed_float3 normal;
    packed_float2 uv;
};

// What a ray finds out of the thing it hit: the instance's material and how its
// normals turn, and the normals at the corners of the triangle.
struct TracedInstance {
    float4x4 normal;
    float4 color;
    float4 material;
    float4 emission;
    float4 surface;
    float4 uv;
    float4 maps;
    texture2d<float> picture;
    texture2d<float> arm;
    texture2d<float> emissionMap;
    const device TracedVertex *vertices;
    const device uint *indices;
    uint triangles;
    uint points;
};

// A number from 0 to 1 that differs from pixel to pixel and from ray to ray, and is
// the same every time: a picture of a scene never changes between two takings.
static float scene_noise(float2 pixel, float index) {
    float2 moved = pixel + index * float2(5.588238, 3.453712);
    return fract(52.9829189 * fract(dot(moved, float2(0.06711056, 0.00583715))));
}

static void scene_frame(float3 normal, thread float3 &across, thread float3 &along) {
    float3 up = abs(normal.y) < 0.99 ? float3(0.0, 1.0, 0.0) : float3(1.0, 0.0, 0.0);
    across = scene_unit(cross(up, normal), float3(1.0, 0.0, 0.0));
    along = cross(normal, across);
}

// Rays tell solid things (mask 1) from clear and soft ones (mask 2).
static bool scene_blocked(thread uint &queries, instance_acceleration_structure structure, float3 origin, float3 direction, float reach, uint mask = 1) {
    intersector<triangle_data, instancing> test;
    test.accept_any_intersection(true);
    ray probe;
    probe.origin = origin;
    probe.direction = direction;
    probe.min_distance = 0.0;
    probe.max_distance = reach;
    if (TANGO_DEBUG) { queries++; }
    return test.intersect(probe, structure, mask).type != intersection_type::none;
}

// How much light gets through along a ray: none past a solid thing, some past a clear
// or soft one (the first it meets), as much as it lets through.
static float scene_passing(thread uint &queries, instance_acceleration_structure structure, const device TracedInstance *instances, uint count,
                           float3 origin, float3 direction, float reach, float4 clear) {
    if (scene_blocked(queries, structure, origin, direction, reach, 1)) { return 0.0; }
    // A miss of the enclosing sphere rules out every transparent blocker.
    if (clear.w == 0.0) { return 1.0; }
    float3 across = cross(clear.xyz - origin, direction);
    if (dot(across, across) > clear.w * clear.w) { return 1.0; }
    intersector<triangle_data, instancing> test;
    test.accept_any_intersection(true);
    ray probe;
    probe.origin = origin;
    probe.direction = direction;
    probe.min_distance = 0.0;
    probe.max_distance = reach;
    if (TANGO_DEBUG) { queries++; }
    intersection_result<triangle_data, instancing> hit = test.intersect(probe, structure, 2);
    if (hit.type != intersection_type::triangle || hit.instance_id >= count) { return 1.0; }
    const device TracedInstance &other = instances[hit.instance_id];
    float holds = saturate(other.material.z) * (1.0 - 0.7 * saturate(other.material.w)) * (1.0 - 0.5 * saturate(other.surface.y));
    return 1.0 - 0.8 * holds;
}
#endif

// Smooth noise in space, from 0 to 1: what makes a soft thing's edge uneven.
static float scene_hash3(float3 p) {
    p = fract(p * 0.3183099 + 0.1);
    p *= 17.0;
    return fract(p.x * p.y * p.z * (p.x + p.y + p.z));
}

static float scene_noise3(float3 p) {
    float3 i = floor(p), f = fract(p);
    float3 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(mix(scene_hash3(i), scene_hash3(i + float3(1, 0, 0)), u.x),
                   mix(scene_hash3(i + float3(0, 1, 0)), scene_hash3(i + float3(1, 1, 0)), u.x), u.y),
               mix(mix(scene_hash3(i + float3(0, 0, 1)), scene_hash3(i + float3(1, 0, 1)), u.x),
                   mix(scene_hash3(i + float3(0, 1, 1)), scene_hash3(i + float3(1, 1, 1)), u.x), u.y), u.z);
}

static float scene_fluff(float3 p) {
    return scene_noise3(p) * 0.55 + scene_noise3(p * 2.17 + 3.1) * 0.3 + scene_noise3(p * 4.63 + 7.7) * 0.15;
}

// The light of the scene's glowing objects on a surface: each a soft ball of light,
// falling off with the square of the distance from its rim.
static float3 scene_glows(constant SceneUniforms &scene, float3 world, float3 normal, float wrap) {
    float3 sum = float3(0.0);
    int count = int(scene.settings.z);
    for (int index = 0; index < 4; index++) {
        if (index >= count) { break; }
        float3 toward = scene.glowPlace[index].xyz - world;
        float far = length(toward);
        float size = max(scene.glowPlace[index].w, 0.001);
        float facing = (dot(normal, toward / max(far, 1e-4)) + wrap) / (1.0 + wrap);
        float reach = size * size / (far * far + size * size * 0.25);
        sum += scene.glowColor[index].rgb * saturate(facing) * reach;
    }
    return sum;
}


// MARK: Clouds

// A cloud: vapor in the object's box (from -0.5 to 0.5 each way), marched through
// along each ray. Its density is a cumulus (a long base and five billows over it,
// flattened beneath) worn away by noise read from a small 3D texture made once.
static float cloud_sdf(float3 p) {
    // A long base, and over it billows of different sizes, the largest in the middle,
    // joined with small fillets so each reads as its own.
    float3 b = float3(max(abs(p.x) - 0.27, 0.0), (p.y + 0.19) * 1.15, p.z);
    float d = length(b) - 0.15;
    float3 lobes[5] = { float3(-0.2, -0.05, 0.03), float3(-0.04, 0.08, -0.03), float3(0.13, 0.13, 0.02),
                        float3(0.29, -0.04, 0.0), float3(0.03, -0.02, 0.17) };
    float sizes[5] = { 0.16, 0.2, 0.19, 0.13, 0.14 };
    for (int index = 0; index < 5; index++) {
        float e = length(p - lobes[index]) - sizes[index];
        float k = 0.06;
        float fillet = max(k - abs(e - d), 0.0);
        d = min(d, e) - fillet * fillet * (0.25 / k);
    }
    // Flatter underneath, as a cloud's base is.
    return max(d, -(p.y + 0.3) * 1.5);
}

// How thick the vapor is at a point of the box, from 0. `detail` adds the small billows
// and wisps; the light march leaves them out. `depth` is how far inside the shape it is.
static float cloud_density(float3 p, float sdf, constant ObjectUniforms &object, texture3d<float> noise, sampler pick, bool detail) {
    float coverage = object.volume.y, fluffiness = object.volume.z, drift = object.volume.w, seed = object.surface.z;
    float inside = -sdf + (coverage - 0.5) * 0.22;
    float shape = saturate(inside * 5.5 + 0.35);
    if (shape <= 0.0) { return 0.0; }
    float3 moved = float3(drift, drift * 0.12, seed * 0.37);
    // Large billows: the cauliflower of a cumulus.
    // The noise sits mostly between 0.55 and 0.9: spread to the whole range.
    float low = saturate((noise.sample(pick, p * 2.3 + moved).r - 0.55) / 0.35);
    float wear = (1.0 - low) * mix(0.45, 0.9, fluffiness);
    float d = saturate((shape - wear) / max(1.0 - wear, 0.05));
    if (detail && d > 0.0 && d < 0.95) {
        // Small billows and wisps, only at the edge, where the vapor is thin.
        float4 fine = noise.sample(pick, p * 4.6 + moved * 1.6 + float3(0.0, -drift * 0.25, 0.0));
        float wisps = saturate((fine.g * 0.6 + fine.b * 0.3 + fine.a * 0.1 - 0.45) / 0.4);
        float below = saturate(0.45 - (p.y + 0.5) * 1.4);
        wisps = mix(wisps, 1.0 - wisps, below);
        d = saturate(d - wisps * (1.0 - d) * mix(0.2, 0.6, fluffiness));
    }
    return d * smoothstep(0.0, 0.16, saturate(p.y + 0.5));
}

static float cloud_phase(float cosine, float g) {
    float g2 = g * g;
    return (1.0 - g2) / (4.0 * M_PI_F * pow(max(1.0 + g2 - 2.0 * g * cosine, 1e-4), 1.5));
}

static uint cloud_hash(uint x) {
    x ^= x >> 16; x *= 0x7feb352du; x ^= x >> 15; x *= 0x846ca68bu; x ^= x >> 16;
    return x;
}

#if !TANGO_TRACED && !TANGO_CUTOUT
fragment float4 cloud_fragment(SceneVertex in [[stage_in]],
                               constant SceneUniforms &scene [[buffer(1)]],
                               constant ObjectUniforms &object [[buffer(2)]],
                               depth2d<float> solid [[texture(1)]],
                               texture3d<float> noise [[texture(2)]],
                               sampler pick [[sampler(1)]],
                               SCENE_ENVIRONMENT) {
    // In the box's own space: from the eye, through this point of its near face.
    float4x4 toBox = transpose(object.normal);
    float3 rayOrigin = scene.camera.xyz;
    if (scene.viewProjection[2].w == 0 && scene.viewProjection[3].w == 1) {
        float3 forward = normalize(scene.inverseViewProjection[2].xyz);
        rayOrigin = in.world - forward * dot(in.world - rayOrigin, forward);
    }
    float3 eye = (toBox * float4(rayOrigin, 1.0)).xyz;
    float3 entry = (toBox * float4(in.world, 1.0)).xyz;
    float3 way = scene_unit(entry - eye, float3(0.0, 0.0, -1.0));
    // A way along an axis has a zero part, and 1/0 times 0 at the box's face is not a
    // number (fast math makes even the infinity undefined): a part that small is taken
    // as a tiny one of its sign, which crosses the box the same way.
    float3 inverse_ = 1.0 / select(way, copysign(float3(1e-6), way), abs(way) < 1e-6);
    float3 near = (-0.5 - eye) * inverse_, far = (0.5 - eye) * inverse_;
    float3 lowest = min(near, far), highest = max(near, far);
    float enter = max(max(max(lowest.x, lowest.y), lowest.z), 0.0);
    float leave = min(min(highest.x, highest.y), highest.z);
    if (leave <= enter) { discard_fragment(); }
    // How far a solid thing in front stops the march: its depth here.
    float stop = scene.shadow.z > 0.5 ? solid.read(uint2(in.position.xy)) : 1.0;

    const int steps = 56;
    float step_ = (leave - enter) / float(steps);
    // Each pixel starts a different share of a step in, the same every time: no bands.
    float jitter = float(cloud_hash(uint(in.position.x) * 1973u + uint(in.position.y) * 9277u) & 0xFFFFu) / 65536.0;
    float3 worldWay = (object.model * float4(way, 0.0)).xyz;
    float worldStep = length(worldWay) * step_;
    float3 toLight = scene_unit(scene.lightDirection.xyz, float3(0.0, 1.0, 0.0));
    float3 lightWay = scene_unit((toBox * float4(toLight, 0.0)).xyz, float3(0.0, 1.0, 0.0));
    float lightStep = 0.035;
    float lightWorld = length((object.model * float4(lightWay, 0.0)).xyz) * lightStep;
    float cosine = dot(scene_unit(worldWay, float3(0.0, 0.0, -1.0)), toLight);
    // Forward scattering for the silver lining, a little backward for the lit side.
    float phase = mix(cloud_phase(cosine, 0.65), cloud_phase(cosine, -0.2), 0.35);
    float sigma = 22.0 * max(object.volume.x, 0.0);
    float3 sky = scene_surroundings(scene, SCENE_ENV, float3(0.0, 1.0, 0.0), 1.0);
    float3 ground = scene_surroundings(scene, SCENE_ENV, float3(0.0, -1.0, 0.0), 1.0);
    float3 albedo = object.color.rgb;

    float through = 1.0;
    float3 light = float3(0.0);
    for (int index = 0; index < steps; index++) {
        float t = enter + (float(index) + jitter) * step_;
        float3 p = eye + way * t;
        if (stop < 1.0) {
            float4 clip = scene.viewProjection * (object.model * float4(p, 1.0));
            if (clip.z > stop * clip.w) { break; }
        }
        // Outside the vapor the shape says how far off it is at least: the steps that
        // would land in that empty room are passed over. They would have found nothing,
        // so the picture is the same.
        float sdf = cloud_sdf(p);
        float away = sdf - (0.064 + (object.volume.y - 0.5) * 0.22);
        if (away > 0.0) {
            index += int(min(away / (1.15 * max(step_, 1e-5)), float(steps)));
            continue;
        }
        float d = cloud_density(p, sdf, object, noise, pick, true);
        if (d <= 0.001) { continue; }
        // The light that reaches this point through the cloud toward the light: six hops,
        // each longer than the last, so it sees across the whole cloud.
        float toward = 0.0, reach = 0.0;
        for (int hop = 1; hop <= 6; hop++) {
            float length_ = lightStep * float(hop);
            reach += length_;
            float3 q = p + lightWay * reach;
            toward += cloud_density(q, cloud_sdf(q), object, noise, pick, false) * length_;
        }
        float reaching = exp(-sigma * toward * lightWorld / lightStep);
        // Dark edges where light has had little cloud to scatter in (the powder effect).
        float powder = 1.0 - exp(-sigma * d * 0.25);
        float3 sun = scene.lightColor.rgb * reaching * phase * mix(1.0, powder * 2.0, 0.5) * 7.0;
        // The sky above lights the top, the ground the base, and deeper inside less of
        // either reaches: a blue-gray base under a bright top.
        float height = saturate(p.y + 0.5);
        float depthIn = saturate(-sdf * 5.0);
        float3 ambient = mix(mix(ground, sky, 0.65) * 0.22, sky * 0.8, smoothstep(0.1, 0.95, height)) * (1.0 - 0.65 * depthIn);
        // Glowing things in the scene (lightning) light it from inside.
        float3 glow = float3(0.0);
        int count = int(scene.settings.z);
        for (int g = 0; g < 4; g++) {
            if (g >= count) { break; }
            float3 to = scene.glowPlace[g].xyz - (object.model * float4(p, 1.0)).xyz;
            float size = max(scene.glowPlace[g].w, 0.001);
            glow += scene.glowColor[g].rgb * size * size / (dot(to, to) + size * size * 0.25);
        }
        float3 lit = (sun + ambient + glow) * albedo + object.emission.rgb;
        float passing = exp(-sigma * d * worldStep);
        light += through * lit * (1.0 - passing);
        through *= passing;
        if (through < 0.01) { through = 0.0; break; }
    }
    // How much of the cloud there is: its light and what it covers alike, so it fades.
    return float4(scene_fog(scene, light, 1.0 - through, enter * length(worldWay)) * scene.settings.x, 1.0 - through) * saturate(object.material.z);
}
#endif

// MARK: The noise clouds are worn by

static float3 noise_point(int3 cell, int period) {
    int3 c = ((cell % period) + period) % period;
    uint h = cloud_hash(uint(c.x) * 73856093u ^ uint(c.y) * 19349663u ^ uint(c.z) * 83492791u);
    return float3(float(h & 1023u), float((h >> 10) & 1023u), float((h >> 20) & 1023u)) / 1023.0;
}

// Worley: near a scattered point is 1, far from every one 0. Wraps round its period.
static float noise_worley(float3 p, int period) {
    float3 cell = floor(p);
    float best = 9.0;
    for (int z = -1; z <= 1; z++) {
        for (int y = -1; y <= 1; y++) {
            for (int x = -1; x <= 1; x++) {
                int3 c = int3(cell) + int3(x, y, z);
                float3 at = float3(c) + noise_point(c, period);
                float3 o = p - at;
                best = min(best, dot(o, o));
            }
        }
    }
    return 1.0 - saturate(sqrt(best));
}

// Smooth value noise that wraps round its period.
static float noise_value(float3 p, int period) {
    float3 cell = floor(p), f = fract(p);
    float3 u = f * f * (3.0 - 2.0 * f);
    int3 c = int3(cell);
    float v000 = noise_point(c, period).x, v100 = noise_point(c + int3(1, 0, 0), period).x;
    float v010 = noise_point(c + int3(0, 1, 0), period).x, v110 = noise_point(c + int3(1, 1, 0), period).x;
    float v001 = noise_point(c + int3(0, 0, 1), period).x, v101 = noise_point(c + int3(1, 0, 1), period).x;
    float v011 = noise_point(c + int3(0, 1, 1), period).x, v111 = noise_point(c + int3(1, 1, 1), period).x;
    return mix(mix(mix(v000, v100, u.x), mix(v010, v110, u.x), u.y), mix(mix(v001, v101, u.x), mix(v011, v111, u.x), u.y), u.z);
}

// Red: Perlin-Worley, value noise shaped by billowing Worley; green, blue, alpha:
// Worley at three finer sizes. All wrap round the texture.
#if !TANGO_TRACED && !TANGO_CUTOUT
kernel void cloud_noise(texture3d<float, access::write> out [[texture(0)]], uint3 id [[thread_position_in_grid]]) {
    if (id.x >= out.get_width() || id.y >= out.get_height() || id.z >= out.get_depth()) { return; }
    float3 at = (float3(id) + 0.5) / float(out.get_width());
    float value = noise_value(at * 4.0, 4) * 0.5 + noise_value(at * 8.0, 8) * 0.3 + noise_value(at * 16.0, 16) * 0.2;
    float w1 = noise_worley(at * 4.0, 4), w2 = noise_worley(at * 8.0, 8), w3 = noise_worley(at * 16.0, 16);
    float billows = w1 * 0.625 + w2 * 0.25 + w3 * 0.125;
    float shaped = saturate((value - (billows - 1.0)) / (1.0 - (billows - 1.0)));
    out.write(float4(shaped, w2, w3, noise_worley(at * 32.0, 32)), id);
}
#endif

#if TANGO_TRACED
// A shadow ends at the lamp. An object behind it cannot block it.
static uint local_shadows(thread uint &queries, constant SceneUniforms &scene, constant LocalLight *lights,
                          instance_acceleration_structure structure, float3 origin, float3 normal, float lift, uint phase) {
    uint mask = 0;
#if TANGO_FINISH
    if (!movingInteractive && scene.lightColor.w >= 1.5) { return mask; }
    for (uint i = 0; i < uint(scene.camera.w); i++) {
        constant LocalLight &lamp = lights[i];
        if (lamp.shadow.x < 0.5) { continue; }
        float3 delta = lamp.position.xyz - origin;
        float reach = length(delta);
        if (reach <= lift || dot(delta, normal) <= 0.0 || lamp_weight(lamp, -delta) <= 0.0) { continue; }
        if (lamp.shadow.y <= 0.0) {
            if (scene_blocked(queries, structure, origin, delta / reach, reach - lift, 1)) { mask |= 3u << (2u*i); }
            continue;
        }
        // Performance previews distribute the disk across three frames. Stagger
        // neighboring pixels and lamps so a whole penumbra never switches at once.
        // Other modes and stills evaluate all three samples in the current frame.
        float3 u, v;
        scene_frame(delta / reach, u, v);
        uint hits = 0;
        #pragma clang loop unroll(full)
        for (uint k = 0; k < (movingInteractive ? 1u : 3u); ++k) {
            uint j = movingInteractive ? (phase + i) % 3u : k;
            float angle = 2.3999632 * (float(j) + 3.0 * scene.shadow.w);
            float r = lamp.shadow.y * sqrt((float(j) + 0.5) / 3.0);
            float3 ray = delta + r * (cos(angle)*u + sin(angle)*v);
            float lengthToDisk = length(ray);
            if (scene_blocked(queries, structure, origin, ray / lengthToDisk, lengthToDisk - lift, 1)) { hits++; }
        }
        mask |= (movingInteractive ? hits * 3u : hits) << (2u*i);
    }
#endif
    return mask;
}

// What a ray finds first among the things it may see (`mask`), lit as it is there: its
// surroundings, the light unless something solid is in the way, the glows, a mirror of
// its surroundings, and its own light. w is 0 when it finds nothing.
static float4 scene_found(thread uint &queries, constant SceneUniforms &scene, constant LocalLight *lights, SCENE_ENV_PARAMS, instance_acceleration_structure structure,
                          const device TracedInstance *instances, float3 from, float3 direction,
                          float lift, float3 toLight, uint mask, float spread, uint phase) {
    intersector<triangle_data, instancing> finder;
    ray probe;
    probe.origin = from;
    probe.direction = direction;
    probe.min_distance = 0.0;
    probe.max_distance = 1000.0;
    if (TANGO_DEBUG) { queries++; }
    intersection_result<triangle_data, instancing> hit = finder.intersect(probe, structure, mask);
    if (hit.type != intersection_type::triangle || hit.instance_id >= uint(scene.settings.w)) { return float4(0.0); }
    const device TracedInstance &other = instances[hit.instance_id];
    if (hit.primitive_id >= other.triangles) { return float4(0.0); }
    const device uint *triangle = other.indices + hit.primitive_id * 3;
    if (any(uint3(triangle[0], triangle[1], triangle[2]) >= other.points)) { return float4(0.0); }
    TracedVertex a = other.vertices[triangle[0]];
    TracedVertex b = other.vertices[triangle[1]];
    TracedVertex c = other.vertices[triangle[2]];
    float2 weight = hit.triangle_barycentric_coord;
    float first = 1.0 - weight.x - weight.y;
    float3 own = float3(a.normal) * first + float3(b.normal) * weight.x + float3(c.normal) * weight.y;
    float2 uv = float2(a.uv) * first + float2(b.uv) * weight.x + float2(c.uv) * weight.y;
    uv = uv * other.uv.xy + other.uv.zw;
    // Adjacent rays need not hit the same triangle. Use an explicit mip instead of
    // derivatives across unrelated surfaces.
    constexpr sampler pick(filter::linear, mip_filter::linear, address::repeat);
    // Broaden distant glossy samples while retaining sharp mirrors.
    float mip = clamp(log2(1.0 + spread * spread * hit.distance * 32.0), 0.0, 5.0);
    float3 base = other.color.rgb * other.picture.sample(pick, uv, level(mip)).rgb;
    float3 emission = other.emission.rgb * other.emissionMap.sample(pick, uv, level(mip)).rgb;
    float3 there = scene_unit((other.normal * float4(own, 0.0)).xyz, -direction);
    if (dot(there, direction) > 0.0) { there = -there; }
    float otherMetal = saturate(other.material.x);
    float otherRough = clamp(other.material.y, 0.045, 1.0);
    float ao = 1.0;
    if (other.maps.y > 0.5) {
        float3 arm = other.arm.sample(pick, uv, level(mip)).rgb;
        uint channels = uint(other.maps.w + 0.5);
        if (channels & 1u) { otherRough = clamp(arm.g, 0.045, 1.0); }
        if (channels & 2u) { otherMetal = saturate(arm.b); }
        ao = arm.r;
    }
    float3 place = from + direction * hit.distance;
    float otherLit = saturate(dot(there, toLight));
    if (!TANGO_REFLECTIONS && (movingInteractive || scene.lightColor.w < 1.5) && otherLit > 0.0 && scene_blocked(queries, structure, place + there * lift, toLight, 1000.0, 1)) { otherLit = 0.0; }
    float3 found = base * (1.0 - otherMetal) * (ao * scene_surroundings(scene, SCENE_ENV, there, 1.0) + scene.lightColor.rgb * otherLit / M_PI_F
            + scene_glows(scene, place, there, saturate(other.surface.y)))
        + mix(float3(0.04), base, otherMetal) * mix(1.0, ao, otherRough) * scene_surroundings(scene, SCENE_ENV, reflect(direction, there), otherRough)
        + emission;
    found += local_lighting(scene, lights, place, there, -direction, base * (1.0 - otherMetal), mix(float3(0.04), base, otherMetal), otherRough,
                            local_shadows(queries, scene, lights, structure, place + there * lift, there, lift, phase));
    // The primary segment is fogged separately. Account only for the extra distance.
    float traveled = distance(from, scene.camera.xyz);
    return float4(scene_fog(scene, found, 1.0, min(traveled, scene.environment.w) + hit.distance), 1.0);
}
#endif

fragment float4 SCENE_FRAGMENT(SceneVertex in [[stage_in]], bool front [[front_facing]],
                               constant SceneUniforms &scene [[buffer(1)]],
                               constant ObjectUniforms &object [[buffer(2)]],
                               constant LocalLight *lights [[buffer(6)]],
                               depth2d<float> shadows [[texture(8)]],
#if TANGO_TRACED
                               instance_acceleration_structure structure [[buffer(3)]],
                               const device TracedInstance *instances [[buffer(4)]],
#endif
                               texture2d<float> picture [[texture(0)]],
                               sampler pictureSampler [[sampler(0)]],
                               SCENE_ENVIRONMENT,
                               texture2d<float> bumps [[texture(5)]],
                               texture2d<float> arm [[texture(6)]],
                               texture2d<float> behind [[texture(9)]],
                               texture2d<float> emissionMap [[texture(7)]]) {
    float3 normal = scene_unit(in.normal, float3(0.0, 1.0, 0.0));
    if (!front) { normal = -normal; }
    if (object.detail.w == 2.0 && object.detail.y != 0.0) {
        float3 face = scene_unit(cross(dfdy(in.world), dfdx(in.world)), normal);
        normal = dot(face, normal) < 0.0 ? -face : face;
    }
    float3 geometric = normal;
    float2 uv = in.uv * object.uv.xy + object.uv.zw;
    if (object.maps.x > 0.5 && object.maps.z > 0.0) {
        // The normal map turns the normal within the surface's frame, found from how the
        // place and the picture coordinates change across the pixel (Schüler's cotangent
        // frame), so a shape or a model needs no tangents of its own. Metal's screen runs
        // down, so `t` and `b` come out along -u and -v: red (along u) takes -t, and green,
        // up the picture (OpenGL's convention), which is -v, takes b.
        float3 dp1 = dfdx(in.world), dp2 = dfdy(in.world);
        float2 duv1 = dfdx(uv), duv2 = dfdy(uv);
        float3 dp2perp = cross(dp2, normal), dp1perp = cross(normal, dp1);
        float3 t = dp2perp * duv1.x + dp1perp * duv2.x;
        float3 b = dp2perp * duv1.y + dp1perp * duv2.y;
        float most = max(dot(t, t), dot(b, b));
        if (most > 1e-20) {
            float scale = rsqrt(most) * object.maps.z;
            float3 m = bumps.sample(pictureSampler, uv).xyz * 2.0 - 1.0;
            normal = scene_unit(-t * scale * m.x + b * scale * m.y + normal * m.z, normal);
        }
    }
    float3 toEye = scene.viewProjection[3].w == 1 && scene.viewProjection[2].w == 0
        ? -normalize(scene.inverseViewProjection[2].xyz) : scene_unit(scene.camera.xyz - in.world, normal);
    float4 texel;
#if TANGO_FINISH
    if (useDetail && object.detail.w == 1.0) {
        // Project the standalone rock color like its relief. Reconstruct
        // object space without a varying or a per-fragment matrix inverse.
        float3 delta = in.world - object.model[3].xyz;
        float3 axis = scene_unit((float4(delta, 0) * object.normal).xyz, float3(0,1,0));
        float3 w = axis * axis;
        w *= w;
        w /= dot(w, float3(1));
        float3 at = axis * 0.5 + 0.5;
        texel = picture.sample(pictureSampler, at.yz * object.uv.xy + object.uv.zw) * w.x
              + picture.sample(pictureSampler, at.zx * object.uv.xy + object.uv.zw) * w.y
              + picture.sample(pictureSampler, at.xy * object.uv.xy + object.uv.zw) * w.z;
    } else
#endif
    { texel = picture.sample(pictureSampler, uv); }
#if TANGO_CUTOUT
    if (texel.a < object.detail.x) { discard_fragment(); }
#endif
#if TANGO_DEBUG
    // Alpha zero keeps the whole destination under premultiplied blending.
    // Each surviving sample adds one to red, in the floating-point light target.
    if (scene.wind.w == 9.0) { return float4(1, 0, 0, 0); }
    if (!TANGO_TRACED && scene.wind.w == 10.0) { return float4(0, 0, 0, 1); }
#endif
    float3 base = object.color.rgb * texel.rgb;
    float metalness = saturate(object.material.x);
    float roughness = clamp(object.material.y, 0.045, 1.0);
    float occlusion = 1.0;
    if (object.maps.y > 0.5) {
        float3 packed = arm.sample(pictureSampler, uv).rgb;
        uint from = uint(object.maps.w + 0.5);
        if (from & 1u) { roughness = clamp(packed.g, 0.045, 1.0); }
        if (from & 2u) { metalness = saturate(packed.b); }
        occlusion = packed.r;
    }
#if TANGO_FINISH
    if (useDetail && object.grain.y > 0.0) { surface_detail(object, in, uv, base, normal, metalness, roughness); }
#endif
    // Water gathers on upward faces. Wind wrinkles the film between impacts.
    if (scene.surfaceWeather.x > 0.0 && normal.y > 0.4) {
        float film = scene.surfaceWeather.x * smoothstep(0.4, 0.94, normal.y);
        float2 p = in.world.xz * 3.7;
        float2 cell = floor(p);
        float2 f = fract(p) - 0.5;
        float seed = fract(dot(fract(cell * float2(0.1031, 0.1137)), float2(17.3, 29.7)));
        float age = fract(scene.weather.z * 1.7 + seed);
        float radius = length(f);
        float ring = (radius - age * 0.45) * 48.0;
        float splash = sin(ring) * exp(-ring * ring * 0.18) * (1.0 - age) * scene.weather.x;
        float2 ripple = f * splash * 0.14 + 0.007 * sin(p.yx * 11.0 + scene.wind.xy * scene.weather.z);
        normal = normalize(normal + float3(ripple.x, 0, ripple.y) * film);
        base *= 1.0 - film * 0.53;
        roughness = mix(roughness, 0.085, film);
    }
    if (scene.surfaceWeather.y > 0.0) {
        float cover = smoothstep(0.14, 0.78, normal.y + 0.09 * sin(in.world.x * 7.0 + in.world.z * 3.0)) * scene.surfaceWeather.y;
        base = mix(base, float3(0.82, 0.9, 1.0), cover);
        roughness = mix(roughness, 0.84, cover);
        metalness *= 1.0 - cover;
    }
#if TANGO_DEBUG
    // SceneDebugMode.shaderID. Inspect the actual mapped, worn and wet finish.
    if (scene.wind.w == 2.0) { return float4(normal * 0.5 + 0.5, 1); }
    if (scene.wind.w == 3.0) { return float4(float3(roughness), 1); }
    if (scene.wind.w == 4.0) { return float4(float3(metalness), 1); }
#endif
    float3 mirror = mix(float3(0.04), base, metalness);
    float3 matte = base * (1.0 - metalness);
    float facing = max(dot(normal, toEye), 1e-4);
    // How much of it is there (opacity), and how much of what is there light passes
    // through, bent (transmission): glass, water.
    float opacity = saturate(object.material.z);
    float transmission = saturate(object.material.w);
    float softness = saturate(object.surface.y);
    // Where on a soft thing it is denser or thinner, counted from where the object
    // stands, so it stays with the thing as it moves.
    float fluff = softness > 0.0 ? scene_fluff((in.world - object.model[3].xyz) * 3.2) : 0.5;
    float3 through = float3(0.0);
    float throughCover = 0.0;

    float3 toLight = scene_unit(scene.lightDirection.xyz, float3(0.0, 1.0, 0.0));
    float lit = saturate(dot(normal, toLight));
    // Light wraps round a soft thing, past where it would turn away from a hard one.
    float wrap = softness * 0.85;
    float wrapped = saturate((dot(normal, toLight) + wrap) / (1.0 + wrap));
    // How much of the light arrives, and how much of its surroundings a surface sees.
    float shade = 1.0;
    float open = 1.0;
    uint blocked = 0;
    float3 seen = scene_surroundings(scene, SCENE_ENV, reflect(-toEye, normal), roughness);
#if TANGO_TRACED
    // Per fragment, including secondary lighting. The increments and the
    // sole read compile out of every production shader.
    uint queries = 0;
    if (scene.settings.y > 0.5) {
        // A ray starts a little off the surface, by more the further away it is seen
        // from, so that at any size it does not land on the surface it left.
        float lift = 0.0015 * max(distance(scene.camera.xyz, in.world), 0.05);
        float3 from = in.world + geometric * lift;
        uint phase = uint(scene.wind.z) + uint(in.position.x) + 2u * uint(in.position.y);
        blocked = local_shadows(queries, scene, lights, structure, from, normal, lift, phase);
        float4 clear = scene.clearBounds;
        float3 across, along;
        // The light has a size, so a shadow is soft at its edge: several rays to
        // places on it.
        bool progressive = !movingInteractive && !TANGO_REFLECTIONS && scene.lightColor.w < 0.0;
        bool interactive = movingInteractive || TANGO_REFLECTIONS || scene.lightColor.w > 0.5;
        // Keep Automatic's glossy reflections during refinement. A mapped
        // directional shadow already covers the light, so trace only without a map.
        bool reflections = !movingInteractive && (TANGO_REFLECTIONS || scene.lightColor.w > 1.5 || progressive);
        // The five still samples each cover a different part of the light and
        // hemisphere. Rotate the sequence per pixel to break up banding.
        if (progressive && scene.shadow.x <= 0.0 && lit > 0.0) {
            scene_frame(toLight, across, along);
            float turn = scene.shadow.w * 2.3999632 + 2.0 * M_PI_F * scene_noise(in.position.xy, 0.0);
            float radius = sqrt((scene.shadow.w + 0.5) / 5.0) * scene.lightDirection.w;
            float3 toward = normalize(toLight + (across * cos(turn) + along * sin(turn)) * radius);
            shade = scene_passing(queries, structure, instances, uint(scene.settings.w), from, toward, 1000.0, clear);
        } else if (!reflections && lit > 0.0 && (interactive || scene.lightDirection.w == 0.0)) {
            shade = scene_passing(queries, structure, instances, uint(scene.settings.w), from, toLight, 1000.0, clear);
        } else if (!reflections && lit > 0.0) {
            scene_frame(toLight, across, along);
            // The places wind outwards in a spiral, turned by a different amount at each
            // pixel: grain too fine to see, where the same places everywhere would band.
            // Most of a picture is wholly in the light or wholly out of it. Six of the
            // places, from the middle to the rim, are asked first; only where they
            // disagree, at a shadow's edge, are the other eighteen.
            // Through clear and soft things light arrives in part, so the six agree when
            // they are within a little of one another, not only when all or none arrive.
            // A soft thing needs no sharper shadow than they give.
            float arriving = 0.0, least = 1.0, most = 0.0;
            float start = 2.0 * M_PI_F * scene_noise(in.position.xy, scene.shadow.w * 3.71);
            for (int pass = 0; pass < 2; pass++) {
                // First every fourth direction, then the three gaps in each group.
                int count = pass == 0 ? 6 : 18;
                #pragma clang loop unroll_count(3)
                for (int i = 0; i < count; i++) {
                    int index = pass == 0 ? 4 * i + 3 : i + i / 3;
                    float turn = start + float(index) * 2.3999632;
                    float out = sqrt((float(index) + 0.5) / 24.0) * scene.lightDirection.w;
                    float3 toward = normalize(toLight + (across * cos(turn) + along * sin(turn)) * out);
                    float passing = scene_passing(queries, structure, instances, uint(scene.settings.w), from, toward, 1000.0, clear);
                    arriving += passing;
                    least = min(least, passing);
                    most = max(most, passing);
                }
                if (pass == 0) {
                    if (most - least < 0.08 || softness > 0.5) {
                        shade = arriving / 6.0;
                        break;
                    }
                } else {
                    shade = arriving / 24.0;
                }
            }
        }
        // Where things are close to one another less of the surroundings reaches them;
        // hardly so for a soft thing, which is not asked.
        scene_frame(normal, across, along);
        float closed = 0.0;
        if (progressive && softness <= 0.5) {
            float turn = scene.shadow.w * 2.3999632 + 2.0 * M_PI_F * scene_noise(in.position.xy, 11.0);
            float ring = (scene.shadow.w + 0.5) / 5.0;
            float3 toward = (across * cos(turn) + along * sin(turn)) * sqrt(ring) + normal * sqrt(1.0 - ring);
            closed = scene_blocked(queries, structure, from, toward, 0.6) ? 16.0 : 0.0;
        } else if (!interactive && softness <= 0.5) {
            float begin = 2.0 * M_PI_F * scene_noise(in.position.xy, 11.0 + scene.shadow.w * 3.71);
            // Likewise: where five rays spread over the sky above a point find nothing
            // near, the other eleven are not sent.
            for (int pass = 0; pass < 2; pass++) {
                int count = pass == 0 ? 5 : 11;
                #pragma clang loop unroll_count(5)
                for (int i = 0; i < count; i++) {
                    int index = pass == 0 ? 3 * i + 1 : i + (i + 1) / 2;
                    float ring = (float(index) + 0.5) / 16.0;
                    float turn = begin + float(index) * 2.3999632;
                    float3 toward = (across * cos(turn) + along * sin(turn)) * sqrt(ring) + normal * sqrt(1.0 - ring);
                    closed += scene_blocked(queries, structure, from, toward, 0.6) ? 1.0 : 0.0;
                }
                if (pass == 0 && closed == 0.0) { break; }
            }
        }
        open = 1.0 - 0.85 * closed / 16.0;
        // A shiny surface mirrors the other things in the scene, lit as they are.
        if (roughness < (reflections ? 0.32 : 0.5)) {
            float4 found = scene_found(queries, scene, lights, SCENE_ENV, structure, instances, from, reflect(-toEye, normal), lift, toLight, 0xFF, roughness, phase);
            if (found.w > 0.0) { seen = mix(found.rgb, seen, smoothstep(reflections ? 0.22 : 0.25, reflections ? 0.32 : 0.5, roughness)); }
        }
        // Through a clear thing, bent as it enters: the solid things behind it.
        if (!TANGO_REFLECTIONS && transmission > 0.0 && object.grain.x != 2.0) {
            float3 bent = refract(-toEye, normal, 1.0 / max(object.surface.x, 1.0));
            if (dot(bent, bent) < 0.25) { bent = reflect(-toEye, normal); }
            float4 found = scene_found(queries, scene, lights, SCENE_ENV, structure, instances, in.world - geometric * lift, normalize(bent), lift, toLight, 1, roughness, phase);
            if (found.w > 0.0) { through = found.rgb * base; throughCover = 1.0; }
        }
    }
#if TANGO_DEBUG
    if (scene.wind.w == 10.0) { return float4(float(queries), 0, 0, 1); }
#endif
#endif
    if (scene.shadow.x > 0.0) {
        float sun = sunlight_at(scene, shadows, in.world, geometric);
        shade = min(shade, sun);
    }
#if TANGO_DEBUG
    if (scene.wind.w == 6.0) { return float4(float3(shade), 1); }
#endif
    // The one light, by Cook and Torrance with the GGX distribution: what a matte
    // surface spreads, and what a shiny one mirrors of it.
    float3 directMatte = float3(0.0), directShine = float3(0.0), lining = float3(0.0);
    if (lit > 0.0) {
        // Lit from straight behind, the eye and the light are opposite and have no way
        // between them: the normal stands in, which a silhouette's edge is all but along.
        float3 half_ = scene_unit(toEye + toLight, normal);
        float a = roughness * roughness, a2 = a * a;
        float nh = saturate(dot(normal, half_));
        float spread = nh * nh * (a2 - 1.0) + 1.0;
        float distribution = a2 / (M_PI_F * spread * spread);
        // Anisotropic GGX aligned to the object's local X axis, projected
        // into the tangent plane. Opposite signs exchange the two widths.
        if (TANGO_FINISH && object.finish.w != 0.0) {
            float3 axis = object.model[0].xyz;
            float3 tangent = axis - normal * dot(axis, normal);
            if (dot(tangent, tangent) > 1e-10) {
                tangent = normalize(tangent);
                float3 bitangent = cross(normal, tangent);
                float ratio = sqrt(1.0 - 0.9 * abs(object.finish.w));
                float2 widths = max(float2(a / ratio, a * ratio), 0.002);
                if (object.finish.w < 0.0) { widths = widths.yx; }
                float2 h = float2(dot(tangent, half_), dot(bitangent, half_)) / widths;
                float d = dot(h,h) + nh * nh;
                distribution = 1.0 / max(M_PI_F * widths.x * widths.y * d * d, 1e-8);
            }
        }
        float visible = 0.5 / (lit * sqrt(facing * facing * (1.0 - a2) + a2) + facing * sqrt(lit * lit * (1.0 - a2) + a2));
        float3 fresnel = mirror + (1.0 - mirror) * pow(1.0 - saturate(dot(toEye, half_)), 5.0);
        directMatte = matte / M_PI_F * scene.lightColor.rgb * lit * shade;
        directShine = distribution * visible * fresnel * scene.lightColor.rgb * lit * shade * (1.0 - softness);
    }
    if (softness > 0.0) {
        // Soft: the light wraps round it, and where the light is behind it, its thin
        // rim glows (the silver lining of a cloud).
        directMatte = matte / M_PI_F * scene.lightColor.rgb * mix(lit * shade, wrapped * mix(shade, 1.0, 0.45), softness);
        float backlight = pow(saturate(dot(-toEye, toLight)), 3.0);
        float rim = pow(1.0 - facing, 2.0);
        lining = base * scene.lightColor.rgb * backlight * rim * softness * 0.9 * (0.6 + 0.8 * fluff);
        open = mix(open, 1.0, softness * 0.7);
    }

#if TANGO_FINISH
    if (useDetail && object.grain.w > 0) {
        float3 diffuse = subsurface_light(scene, object, shadows, in.world, dot(normal, toLight), shade, facing);
        directMatte = mix(directMatte, matte * scene.lightColor.rgb * diffuse / M_PI_F, object.grain.w);
    }
    if (useDetail && object.grain.x == 2.0 && transmission > 0.001) {
        float4 filtered = frosted_light(behind, in.position.xy, roughness);
        through = filtered.rgb * sqrt(base) / max(scene.settings.x, 0.0001);
        throughCover = filtered.a;
    }
#endif
    // The surroundings: what a matte surface gathers, and what a shiny one mirrors,
    // weighed by how much such a surface reflects at this angle (Karis's fit).
    float4 fit = roughness * float4(-1.0, -0.0275, -0.572, 0.022) + float4(1.0, 0.0425, 1.04, -0.04);
    float bend = min(fit.x * fit.x, exp2(-9.28 * facing)) * fit.x + fit.y;
    float2 weigh = float2(-1.04, 1.04) * bend + fit.zw;
    open *= occlusion;
    float3 gathered = scene_surroundings(scene, SCENE_ENV, normal, 1.0) * matte * open;
    float3 mirrored = seen * (mirror * weigh.x + weigh.y) * mix(1.0, open, roughness);

    float3 glowing = matte * scene_glows(scene, in.world, normal, wrap);
    if (softness > 0.0) {
        // Denser and thinner places, a little lighter and darker.
        float vary = mix(1.0, 0.82 + 0.36 * fluff, softness);
        directMatte *= vary;
        gathered *= vary;
        // The edge thins out where the surface turns away, unevenly.
        float edge = softness * 0.55 * (0.55 + 0.9 * fluff);
        opacity *= smoothstep(0.0, max(edge, 1e-3), facing - edge * 0.15);
    }
    // A clear thing covers what is behind it only as much as light does not pass
    // through it; what it mirrors is added over whatever shows through.
#if TANGO_DEBUG
    // The pre-clearcoat mirror lobe includes the ray hit / environment blend,
    // Fresnel weighting, occlusion and the same opacity as the main shader.
    return float4(max(mirrored * opacity * scene.settings.x, 0.0), 1);
#endif
    float cover = opacity * (1.0 - transmission);
    float3 color = (directMatte + gathered + glowing) * cover + (directShine + mirrored + object.emission.rgb * emissionMap.sample(pictureSampler, uv).rgb) * opacity;
    // The silver lining is light through the thin rim: added over it, not thinned with
    // it, and covering what is behind as much as it shines.
    color += lining * saturate(object.material.z);
    cover = saturate(cover + max(lining.r, max(lining.g, lining.b)) * 0.6 * saturate(object.material.z));
    float entering = 1.0 - (0.04 + 0.96 * pow(1.0 - facing, 5.0));
    color += through * transmission * opacity * entering;
    cover = saturate(cover + transmission * opacity * throughCover * entering);
    color += local_lighting(scene, lights, in.world, normal, toEye, matte, mirror, roughness, blocked) * cover;
    if (TANGO_FINISH && object.finish.z > 0.0) {
        float3 rim = scene_surroundings(scene, SCENE_ENV, normal, 1.0) + scene.lightColor.rgb * shade * lit;
        color += rim * sqrt(base) * pow(saturate(1.0 - facing), 4.0) * object.finish.z * cover;
    }
    if (TANGO_FINISH && object.finish.x > 0.0) {
        float coat = object.finish.x * opacity;
        float gloss = object.finish.y;
        float fresnel = 0.04 + 0.96 * pow(saturate(1.0 - facing), 5.0);
        float3 reflected = scene_surroundings(scene, SCENE_ENV, reflect(-toEye, normal), gloss);
        float3 halfVector = scene_unit(toEye + toLight, normal);
        float nh = saturate(dot(normal, halfVector));
        float a2 = max(pow(gloss, 4.0), 0.0001);
        float width = nh * nh * (a2 - 1.0) + 1.0;
        reflected += scene.lightColor.rgb * shade * lit * a2 / (4.0 * M_PI_F * width * width);
        color = mix(color, reflected, coat * fresnel);
        color += coat * local_lighting(scene, lights, in.world, normal, toEye, float3(0.0), float3(0.04), gloss, blocked);
    }
    float reach = distance(scene.camera.xyz, in.world);
    color = scene_fog(scene, color, cover, reach) + light_haze(scene, lights, -toEye, reach) * cover;
    color = scene_mist(scene, color, cover, in.world);
    color += sun_beams(scene, shadows, -toEye, reach, in.position.xy) * cover;
    return float4(color * scene.settings.x, cover);
}
