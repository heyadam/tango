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

static float3 post_curve(float3 color, float4 grade) {
    if (grade.x != 1.0) {
        float luminance = dot(color, float3(0.2126, 0.7152, 0.0722));
        color = max(mix(float3(luminance), color, grade.x), 0.0);
    }
    // ACES, fitted (Narkowicz), then the sRGB curve.
    if (grade.w == 1.0) { color = color / (color + 1.0); }
    else if (grade.w == 2.0) { color = saturate(color); }
    else { color = saturate((color * (2.51 * color + 0.03)) / (color * (2.43 * color + 0.59) + 0.14)); }
    if (grade.y != 1.0) { color = saturate((color - 0.18) * grade.y + 0.18); }
    float3 low = color * 12.92;
    float3 high = 1.055 * pow(color, float3(1.0 / 2.4)) - 0.055;
    return mix(low, high, step(float3(0.0031308), color));
}

// After MSAA, filter only high contrast edges, along the local tangent.
// Use compressed luminance so a single hot reflection cannot dominate.
static float post_luma(float4 value) {
    float brightness = max(0.0, dot(value.rgb, float3(0.2126, 0.7152, 0.0722)));
    return brightness / (1.0 + brightness) + 0.25 * value.a;
}

static float post_depth(float d, float4 settings) {
    return settings.w < 0.0 ? (settings.z - d) / settings.y : settings.z / (d + settings.y);
}

// The blend constant weights this sample by 1 / (previous samples + 1).
fragment float4 post_average(PostVertex in [[stage_in]], texture2d<float> light [[texture(0)]]) {
    return light.read(uint2(in.position.xy));
}

fragment float4 post_tone(PostVertex in [[stage_in]], texture2d<float> light [[texture(0)]],
                          texture2d<float> near [[texture(1)]], texture2d<float> wide [[texture(2)]],
                          depth2d<float> depth [[texture(3)]], constant float4 &grade [[buffer(1)]],
                          constant float4 &shade [[buffer(2)]], constant float4 &finish [[buffer(3)]],
                          sampler pick [[sampler(0)]], constant PostSettings &settings [[buffer(0)]]) {
    float smoothing = finish.x, bounce = finish.y;
    float4 drawn = light.sample(pick, in.uv);
    if (smoothing > 0.0) {
        float2 pixel = 1.0 / float2(light.get_width(), light.get_height());
        float2 dx = float2(pixel.x, 0), dy = float2(0, pixel.y);
        float4 taps[4] = { light.sample(pick, in.uv + dx), light.sample(pick, in.uv - dx),
                           light.sample(pick, in.uv + dy), light.sample(pick, in.uv - dy) };
        // Reuse edge taps for a final bilateral pass on the refined still.
        // Avoid mixing across silhouettes, high contrast and different hues.
        if (finish.z > 0.0) {
            float3 sum = drawn.rgb;
            float weights = 1.0;
            float tolerance = 0.035 + 0.15 * post_luma(drawn);
            for (uint i = 0; i < 4; ++i) {
                float3 diff = taps[i].rgb - drawn.rgb;
                float weight = 0.4 * smoothing * saturate(1.0 - abs(taps[i].a - drawn.a) * 8.0)
                             / (1.0 + dot(diff,diff) / (tolerance * tolerance));
                sum += taps[i].rgb * weight;
                weights += weight;
            }
            drawn.rgb = sum / weights;
        }
        float x = post_luma(taps[0]) - post_luma(taps[1]);
        float y = post_luma(taps[2]) - post_luma(taps[3]);
        float contrast = length(float2(x,y));
        if (contrast > 0.08) {
            float2 offset = float2(-y,x) / contrast * pixel * 0.75;
            float4 edge = (light.sample(pick, in.uv - offset) + light.sample(pick, in.uv + offset)) * 0.5;
            drawn = mix(drawn, edge, 0.65 * smoothing * smoothstep(0.08, 0.3, contrast));
        }
    }
    float cover = saturate(drawn.a);
    float3 own = cover > 0.0 ? drawn.rgb / cover : float3(0.0);
    float3 glow = (near.sample(pick, in.uv).rgb * 0.6 + wide.sample(pick, in.uv).rgb * 0.4) * settings.bloom;
    // Paired opposite taps cancel a flat depth slope. Only nearby foreground
    // samples darken a contact, never the sky or an unrelated distant wall.
    if ((shade.x > 0.0 || bounce > 0.0) && !is_null_texture(depth)) {
        constexpr sampler nearest(filter::nearest, address::clamp_to_edge);
        float d = depth.sample(nearest, in.uv);
        if (d < 1.0) {
            float z = post_depth(d, shade);
            float radius = clamp(0.05 * abs(shade.w) * light.get_height() / (shade.w < 0.0 ? 1.0 : z), 2.0, 36.0);
            float2 pixel = 1.0 / float2(light.get_width(), light.get_height());
            float closed = 0.0;
            float3 indirect = 0.0;
            #pragma unroll
            for (int i = 0; i < 8; i++) {
                float angle = float(i) * 2.3999632;
                float2 offset = float2(cos(angle), sin(angle)) * pixel * radius * (float(i)+1.0) / 8.0;
                float a = post_depth(depth.sample(nearest, in.uv + offset), shade);
                float b = post_depth(depth.sample(nearest, in.uv - offset), shade);
                float delta = z - (a + b) * 0.5;
                float contact = smoothstep(0.001, 0.025, delta) * (1.0 - smoothstep(0.06, 0.2, max(abs(a-z), abs(b-z))));
                closed += contact;
                if (bounce > 0.0 && contact > 0.0) {
                    // Gather the nearer side of a crease. Bound the contribution of
                    // direct reflections and emissive panels before the tone curve.
                    float2 uv = in.uv + (a < b ? offset : -offset);
                    indirect += min(light.sample(pick, uv, level(0)).rgb, 2.0) * contact;
                }
            }
            own += bounce * indirect * min(own + 0.08, 1.0) / 8.0;
            own *= 1.0 - shade.x * closed / 8.0;
        }
    }
    float2 edge = in.uv * 2.0 - 1.0;
    float gain = 1.0 - grade.z * smoothstep(0.15, 2.0, dot(edge, edge));
    float3 inside = post_curve((own + glow) * gain, grade);
    float3 outside = post_curve(glow * gain, float4(grade.x, 1, grade.zw));
    float spill = saturate(max(outside.r, max(outside.g, outside.b)));
    return float4(inside * cover + outside * (1.0 - cover), cover + spill * (1.0 - cover));
}

// Motion in normalized image coordinates, from this sample to the previous
// frame. MetalFX compensates for the projection jitter separately.
kernel void scene_motion(uint2 pixel [[thread_position_in_grid]],
                         constant float4x4 &previous [[buffer(0)]],
                         constant float4 &offsets [[buffer(1)]],
                         depth2d<float, access::read> priorDepth [[texture(5)]],
                         depth2d<float, access::read> depth [[texture(0)]],
                         texture2d<float, access::read> color [[texture(1)]],
                         texture2d<float> history [[texture(2)]],
                         texture2d<float, access::write> vectors [[texture(3)]],
                         texture2d<float, access::write> mask [[texture(4)]]) {
    constexpr sampler pick(filter::linear, address::clamp_to_edge);
    float2 uv = (float2(pixel) + 0.5) / float2(color.get_width(), color.get_height());
    float2 here = uv - offsets.xy;
    float4 clip = previous * float4((here - 0.5) * float2(2, -2), depth.read(pixel), 1);
    float2 old = clip.xy / max(clip.w, 1e-5) * float2(0.5, -0.5) + 0.5;
    // Compare against the sample that actually won the previous depth test.
    // Motion is unjittered, but both depth images were rasterized with jitter.
    float2 prior = old + offsets.zw;
    float2 size = float2(color.get_width(), color.get_height());
    uint2 at = uint2(clamp(prior * size, 0.0, size - 1.0));
    float z = clip.z / max(clip.w, 1e-5);
    float tolerance = max(2e-6, 0.025 * min(abs(z), abs(1.0 - z)));
    bool visible = clip.w > 0.0 && all(prior >= 0.0) && all(prior < 1.0)
                && abs(priorDepth.read(at) - z) <= tolerance;
    // Moving geometry, reflections and precipitation differ from the camera
    // prediction. Favor current shading there, including at disocclusions.
    float3 a = color.read(pixel).rgb;
    float3 b = history.sample(pick, old, level(0)).rgb;
    float3 diff = abs(a - b) / (0.08 + max(a, b));
    float changed = smoothstep(0.16, 0.65, max(diff.r, max(diff.g, diff.b)));
    vectors.write(float4(visible ? old - here : float2(0), 0, 0), pixel);
    mask.write(float4(visible ? changed : 1.0), pixel);
}

// Inspect linear values before bloom, lens blur and grading. Temporal views
// read the textures passed to MetalFX, never the reconstructed output.
fragment float4 post_debug(PostVertex in [[stage_in]],
                           texture2d<float> source [[texture(0)]],
                           depth2d<float> depth [[texture(1)]],
                           constant float4 &settings [[buffer(0)]]) {
    constexpr sampler pick(filter::nearest, address::clamp_to_edge);
    float mode = settings.x;
    if (mode < 0.0) {
        float band = step(0.5, fract((in.position.x + in.position.y) / 24.0));
        return float4(mix(float3(0.16, 0.1, 0.0), float3(0.42, 0.26, 0.03), band), 1);
    }
    if (mode == 1.0) {
        float d = depth.sample(pick, in.uv);
        float distance = max(post_depth(d, settings), 0.0);
        float focus = abs(settings.w);
        return float4(float3(d < 1.0 ? focus / (focus + distance) : 0.0), 1);
    }
    float3 value = source.sample(pick, in.uv).rgb;
    if (mode == 9.0 || mode == 10.0) {
        // Map the resolved sample mean, doubling layers or quadrupling rays per stop.
        float level = log2(max(value.r, 1.0)) * (mode == 9.0 ? 1.0 : 0.5);
        float3 color = mix(float3(0, 0.5, 1), float3(0.05, 0.86, 0.35), saturate(level));
        color = mix(color, float3(1, 0.8, 0), saturate(level - 1.0));
        color = mix(color, float3(1, 0.08, 0.08), saturate(level - 2.0));
        return float4(color * saturate(value.r), 1);
    }
    if (mode == 5.0) { value = pow(value / (1.0 + value), float3(1.0 / 2.2)); }
    if (mode == 7.0) {
        // Signed motion from here to the previous sample in input pixels.
        float2 pixels = value.xy * float2(source.get_width(), source.get_height());
        value = float3(0.5 + 0.5 * pixels / (2.0 + length(pixels)), 0.5);
    }
    if (mode == 8.0) { value = float3(value.r); }
    return float4(value, 1);
}
