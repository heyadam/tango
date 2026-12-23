// The renderer's GLSL. Every colour in and out is premultiplied alpha; blending is
// (ONE, ONE_MINUS_SRC_ALPHA) throughout. Coordinates in render targets are y-down pixels
// with row 0 at the top; only the last pass onto the canvas flips.

/** Places a quad given in a layer's own points (`u_rect`) through `u_matrix` (points to
 * target pixels) and hands the fragment its point (`v_local`) and a texture coordinate
 * (`v_uv`, through `u_uvMatrix`). */
export const QUAD_VERTEX = `#version 300 es
in vec2 a_unit;
uniform vec4 u_rect;
uniform mat3 u_matrix;
uniform mat3 u_uvMatrix;
uniform vec2 u_target;
uniform float u_flipY;
out vec2 v_local;
out vec2 v_uv;
void main() {
  vec2 local = u_rect.xy + a_unit * u_rect.zw;
  vec2 px = (u_matrix * vec3(local, 1.0)).xy;
  vec2 clip = px / u_target * 2.0 - 1.0;
  clip.y *= u_flipY;
  gl_Position = vec4(clip, 0.0, 1.0);
  v_local = local;
  v_uv = (u_uvMatrix * vec3(local, 1.0)).xy;
}
`;

/**
 * Signed distances, in a layer's points, negative inside.
 *
 * Continuous corners (Core Animation's \`.continuous\`, iOS's "squircle"): a corner of
 * radius r starts curving 1.528665 r from the corner along each edge (the extent Apple's
 * curve has, as measured from UIBezierPath), not r. Inside that square of side a the edge
 * is a superellipse |x/a|^n + |y/a|^n = 1, centred on the square's inner corner, whose
 * exponent is chosen so the curve passes where a circular corner of radius r crosses the
 * diagonal (0.29289 r = r(1 - 1/sqrt 2) in from the corner):
 *     a = min(1.528665 r, half the shorter side)
 *     k = 0.29289 r / a,     n = ln 2 / -ln(1 - k)
 * For a small radius n is about 3.26, which keeps the curvature continuous where the
 * edge meets the corner; when the radius nears half the side (a capsule) a shrinks to r,
 * k to 0.29289 and n to 2, a circle, as Core Animation's own curve does.
 * The distance off the curve is the first-order estimate (g - 1) a / |grad g| of the
 * L^n norm g, exact on the curve and good over the width of a stroke.
 */
const SDF = `
float sdContinuousRect(vec2 p, vec2 halfSize, float r) {
  float a = min(r * 1.528665, min(halfSize.x, halfSize.y));
  vec2 q = abs(p) - (halfSize - vec2(a));
  if (a < 1e-4) return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0);
  if (q.x > 0.0 && q.y > 0.0) {
    float k = clamp(0.29289 * r / a, 1e-3, 0.29289);
    float n = 0.693147 / -log(1.0 - k);
    vec2 u = q / a;
    float g = pow(pow(u.x, n) + pow(u.y, n), 1.0 / n);
    vec2 grad = pow(u / g, vec2(n - 1.0));
    return (g - 1.0) * a / max(length(grad), 1e-4);
  }
  return max(q.x, q.y) - a;
}

float sdEllipse(vec2 p, vec2 ab) {
  ab = max(ab, vec2(1e-4));
  float k0 = length(p / ab);
  float k1 = length(p / (ab * ab));
  if (k0 < 1e-5) return -min(ab.x, ab.y);
  return k0 * (k0 - 1.0) / k1;
}

// shape: 0 continuous rounded rectangle, 1 ellipse.
float sdShape(int shape, vec2 local, vec2 size, float radius) {
  vec2 halfSize = size * 0.5;
  vec2 p = local - halfSize;
  return shape == 1 ? sdEllipse(p, halfSize) : sdContinuousRect(p, halfSize, radius);
}

// How much of the pixel around a point lies inside, from its distance; px is a pixel in points.
float coverage(float d, float px) {
  return clamp(0.5 - d / px, 0.0, 1.0);
}
`;

/**
 * Shadows: a Gaussian (sigma = Core Animation's shadowRadius / 2, measured) of a rounded box, after
 * Evan Wallace's "Fast Rounded Rectangle Shadows": exact along x with erf, integrated
 * along y in a few steps. The shadow path is the native renderer's
 * CGPath(roundedRect:) with circular corners, or a circle-cornered box for an ellipse.
 */
const SHADOW = `
float gaussian(float x, float sigma) {
  return exp(-(x * x) / (2.0 * sigma * sigma)) / (2.5066283 * sigma);
}
vec2 erf2(vec2 x) {
  vec2 s = sign(x), a = abs(x);
  x = 1.0 + (0.278393 + (0.230389 + 0.078108 * (a * a)) * a) * a;
  x *= x;
  return s - s / (x * x);
}
float boxShadowX(float x, float y, float sigma, float corner, vec2 halfSize) {
  float delta = min(halfSize.y - corner - abs(y), 0.0);
  float curved = halfSize.x - corner + sqrt(max(0.0, corner * corner - delta * delta));
  vec2 integral = 0.5 + 0.5 * erf2((x + vec2(-curved, curved)) * (0.7071068 / sigma));
  return integral.y - integral.x;
}
float boxShadow(vec2 lower, vec2 upper, vec2 point, float sigma, float corner) {
  vec2 center = (lower + upper) * 0.5;
  vec2 halfSize = (upper - lower) * 0.5;
  point -= center;
  float low = point.y - halfSize.y;
  float high = point.y + halfSize.y;
  float start = clamp(-3.0 * sigma, low, high);
  float end = clamp(3.0 * sigma, low, high);
  float stepSize = (end - start) / 8.0;
  float y = start + stepSize * 0.5;
  float value = 0.0;
  for (int i = 0; i < 8; i++) {
    value += boxShadowX(point.x, point.y - y, sigma, corner, halfSize) * gaussian(y, sigma) * stepSize;
    y += stepSize;
  }
  return value;
}
`;

/**
 * A view's own picture in one pass: its shadow, its fill and its stroke, stroke over fill
 * over shadow, then faded by u_opacity, so a leaf with group opacity needs no target.
 * A stroke is inside the edge (a Core Animation border) or centred on it (a shape's).
 */
export const SHAPE_FRAGMENT = `#version 300 es
precision highp float;
in vec2 v_local;
uniform int u_shape;
uniform vec2 u_size;
uniform float u_radius;
uniform vec4 u_fill;
uniform vec4 u_stroke;
uniform float u_strokeWidth;
uniform int u_strokeCentered;
uniform vec4 u_shadow;
uniform float u_sigma;
uniform vec2 u_shadowOffset;
uniform float u_shadowCorner;
uniform float u_opacity;
out vec4 outColor;
${SDF}
${SHADOW}
void main() {
  float px = max(length(vec2(dFdx(v_local.x), dFdy(v_local.x))), 1e-4);
  float d = sdShape(u_shape, v_local, u_size, u_radius);
  vec4 color = vec4(0.0);
  if (u_fill.a > 0.0) color = u_fill * coverage(d, px);
  if (u_strokeWidth > 0.0 && u_stroke.a > 0.0) {
    float outer = u_strokeCentered == 1 ? d - u_strokeWidth * 0.5 : d;
    float inner = outer + u_strokeWidth;
    float band = coverage(outer, px) - coverage(inner, px);
    color = u_stroke * band + color * (1.0 - u_stroke.a * band);
  }
  if (u_sigma > 0.0 && u_shadow.a > 0.0) {
    float shadow = boxShadow(u_shadowOffset, u_shadowOffset + u_size, v_local, u_sigma, u_shadowCorner);
    color += u_shadow * clamp(shadow, 0.0, 1.0) * (1.0 - color.a);
  }
  outColor = color * u_opacity;
}
`;

/** A texture, optionally cut to a layer's continuous rounded rectangle or ellipse. */
export const TEXTURE_FRAGMENT = `#version 300 es
precision highp float;
in vec2 v_local;
in vec2 v_uv;
uniform sampler2D u_texture;
uniform vec4 u_uvClamp;
uniform float u_opacity;
uniform int u_mask;
uniform vec2 u_maskSize;
uniform float u_maskRadius;
out vec4 outColor;
${SDF}
void main() {
  vec4 color = texture(u_texture, clamp(v_uv, u_uvClamp.xy, u_uvClamp.zw));
  if (u_mask > 0) {
    float px = max(length(vec2(dFdx(v_local.x), dFdy(v_local.x))), 1e-4);
    color *= coverage(sdShape(u_mask - 1, v_local, u_maskSize, u_maskRadius), px);
  }
  outColor = color * u_opacity;
}
`;

/** One direction of a separable Gaussian; sigma and the step are in texels. */
export const BLUR_FRAGMENT = `#version 300 es
precision highp float;
in vec2 v_uv;
uniform sampler2D u_texture;
uniform vec2 u_step;
uniform float u_sigma;
uniform vec4 u_uvClamp;
out vec4 outColor;
void main() {
  float sigma = max(u_sigma, 0.01);
  int reach = int(min(ceil(sigma * 3.0), 40.0));
  vec4 sum = texture(u_texture, v_uv);
  float total = 1.0;
  for (int i = 1; i <= 40; i++) {
    if (i > reach) break;
    float w = exp(-float(i * i) / (2.0 * sigma * sigma));
    vec2 offset = u_step * float(i);
    sum += (texture(u_texture, clamp(v_uv + offset, u_uvClamp.xy, u_uvClamp.zw)) +
            texture(u_texture, clamp(v_uv - offset, u_uvClamp.xy, u_uvClamp.zw))) * w;
    total += 2.0 * w;
  }
  outColor = sum / total;
}
`;
