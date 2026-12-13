// The passes after the scene: the light brighter than white picked out at a smaller size,
// blurred, and added back; then everything toned (ACES) and given the sRGB curve. What is
// drawn has its light times its coverage (premultiplied), so a glow can spill onto the
// clear pixels round a thing, where it is drawn as light over what is behind.

#include <metal_stdlib>
using namespace metal;

struct PostVertex {
    float4 position [[position]];
    float2 uv;
};

// One triangle that covers the picture.
vertex PostVertex post_vertex(uint index [[vertex_id]]) {
    float2 corner = float2((index << 1) & 2, index & 2);
    PostVertex out;
    out.position = float4(corner * 2.0 - 1.0, 0.0, 1.0);
    out.uv = float2(corner.x, 1.0 - corner.y);
    return out;
}

struct PostSettings {
    float2 step;      // one source pixel, as a share of the picture, for the blur
    float bloom;      // how strong the glow is
    float threshold;  // what is picked out: light over this much
};

// The light brighter than the threshold, averaged over four by four pixels of the scene
// (or two by two of a glow, read again at half its size with no threshold).
fragment float4 post_bright(PostVertex in [[stage_in]], texture2d<float> light [[texture(0)]],
                            sampler pick [[sampler(0)]], constant PostSettings &settings [[buffer(0)]]) {
    float3 sum = float3(0.0);
    for (int x = -1; x <= 1; x += 2) {
        for (int y = -1; y <= 1; y += 2) {
            float3 c = light.sample(pick, in.uv + float2(x, y) * settings.step).rgb;
            float most = max(c.r, max(c.g, c.b));
            sum += c * max(most - settings.threshold, 0.0) / max(most, 1e-4);
        }
    }
    return float4(sum * 0.25, 0.0);
}

// A Gaussian blur along one direction, thirteen taps read as seven between pixels.
fragment float4 post_blur(PostVertex in [[stage_in]], texture2d<float> light [[texture(0)]],
                          sampler pick [[sampler(0)]], constant PostSettings &settings [[buffer(0)]]) {
    const float offsets[4] = { 0.0, 1.4117647, 3.2941176, 5.1764706 };
    const float weights[4] = { 0.1964825502, 0.2969069647, 0.0944703979, 0.0103813624 };
    float3 sum = light.sample(pick, in.uv).rgb * weights[0];
    for (int index = 1; index < 4; index++) {
        sum += light.sample(pick, in.uv + settings.step * offsets[index]).rgb * weights[index];
        sum += light.sample(pick, in.uv - settings.step * offsets[index]).rgb * weights[index];
    }
    return float4(sum, 0.0);
}

// Circle of confusion in pixels for a lens of the given aperture diameter. Positive
// in front of the focus plane. Cap the disk to bound both the cost and undersampling.
static float post_coc(float depth, float4 lens) {
    float inverseZ = (depth + lens.z) / lens.w;
    return clamp((inverseZ - lens.x) * lens.y, -14.0, 14.0);
}

fragment float4 post_focus(PostVertex in [[stage_in]], texture2d<float> light [[texture(0)]],
                           depth2d<float> depth [[texture(1)]], constant float4 &lens [[buffer(0)]]) {
    constexpr sampler pick(filter::linear, address::clamp_to_edge);
    uint2 pixel = uint2(in.position.xy);
    float center = post_coc(depth.read(pixel), lens);
    float4 sum = light.read(pixel);
    float radius = abs(center);
    if (radius < 0.5) { return sum; }

    // Sample a disk on a golden-angle spiral. Keep sharp foreground details out of
    // blurred backgrounds. A defocused foreground can gather what lies behind it.
    float2 texel = 1.0 / float2(light.get_width(), light.get_height());
    float weight = 1.0;
    float2 axis = float2(1.0, 0.0);
    const float2 turn = float2(-0.73736888, 0.67549029);
    for (int i = 0; i < 40; i++) {
        float r = radius * sqrt((float(i) + 0.5) / 40.0);
        float2 uv = in.uv + axis * texel * r;
        float other = post_coc(depth.sample(pick, uv), lens);
        float w = other > center ? saturate(abs(other) - r + 0.5) : 1.0;
        sum += light.sample(pick, uv) * w;
        weight += w;
        axis = axis * turn.x + float2(-axis.y, axis.x) * turn.y;
    }
    return sum / weight;
}

static float3 post_curve(float3 color) {
    // ACES, fitted (Narkowicz), then the sRGB curve.
    color = saturate((color * (2.51 * color + 0.03)) / (color * (2.43 * color + 0.59) + 0.14));
    float3 low = color * 12.92;
    float3 high = 1.055 * pow(color, float3(1.0 / 2.4)) - 0.055;
    return mix(low, high, step(float3(0.0031308), color));
}

fragment float4 post_tone(PostVertex in [[stage_in]], texture2d<float> light [[texture(0)]],
                          texture2d<float> near [[texture(1)]], texture2d<float> wide [[texture(2)]],
                          sampler pick [[sampler(0)]], constant PostSettings &settings [[buffer(0)]]) {
    float4 drawn = light.sample(pick, in.uv);
    float cover = saturate(drawn.a);
    float3 own = cover > 0.0 ? drawn.rgb / cover : float3(0.0);
    float3 glow = (near.sample(pick, in.uv).rgb * 0.6 + wide.sample(pick, in.uv).rgb * 0.4) * settings.bloom;
    float3 inside = post_curve(own + glow);
    float3 outside = post_curve(glow);
    float spill = saturate(max(outside.r, max(outside.g, outside.b)));
    return float4(inside * cover + outside * (1.0 - cover), cover + spill * (1.0 - cover));
}
