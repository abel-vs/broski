#include <metal_stdlib>
using namespace metal;

// Must match `PersonaUniforms` in Renderer.swift (all 16-byte aligned members).
struct PersonaUniforms {
    float4x4 viewProjection;  // camera, with the head's screen offset folded in
    float4x4 model;           // head pose (rotation + translation + scale)
    float4 eyes;              // lEyeBlink, rEyeBlink, smileEyes, glow
    float4 look;              // glowWidth, shading, dark (0…1), eyeScale
    float4 gaze;              // eyeOffset.x, eyeOffset.y, time, squint
    float4 body;              // neckTop.x, bodyShift.x, breath, neckTop.y (block units)
    float4 canvas;            // block center x, block center y (px), block size u (px), pixel scale
};

// MARK: - Palettes

static float3 ramp(float t, float3 c0, float t0, float3 c1, float t1) {
    return mix(c0, c1, smoothstep(t0, t1, t));
}

// Head colour by height on the head (t = -1 chin … +1 crown).
static float3 headLight(float t) {
    float3 c = float3(1.00, 0.86, 0.25);                               // chin yellow
    c = ramp(t, c, -1.00, float3(1.00, 0.58, 0.22), -0.55);             // orange
    c = ramp(t, c, -0.55, float3(0.97, 0.38, 0.43), -0.05);             // coral / red
    c = ramp(t, c, -0.05, float3(0.86, 0.40, 0.60), 0.45);              // pink
    c = ramp(t, c, 0.45, float3(0.63, 0.53, 0.87), 1.00);               // lavender crown
    return c;
}

static float3 headDark(float t) {
    float3 c = float3(0.86, 0.93, 1.00);                               // white-hot chin
    c = ramp(t, c, -1.00, float3(0.36, 0.58, 1.00), -0.55);
    c = ramp(t, c, -0.55, float3(0.16, 0.38, 1.00), 0.10);
    c = ramp(t, c, 0.10, float3(0.10, 0.24, 0.92), 1.00);               // deep blue crown
    return c;
}

// MARK: - SDF helpers

static float sdRoundBox(float2 p, float2 b, float r) {
    float2 q = abs(p) - b + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

// Upper arc of a ring: the "^" of happy, smiling eyes.
static float sdArc(float2 p, float radius, float thickness, float halfAngle) {
    p.x = abs(p.x);
    float2 sc = float2(sin(halfAngle), cos(halfAngle));
    float d = (sc.y * p.x > sc.x * p.y) ? length(p - sc * radius) : abs(length(p) - radius);
    return d - thickness;
}

// Interpolate half-width with matching tangents at each traced shoulder landmark.
static float profileWidth(float y, float2 a, float2 b, float slopeA, float slopeB) {
    float span = b.x - a.x;
    float t = saturate((y - a.x) / span);
    return mix(a.y, b.y, t * t * (3.0 - 2.0 * t))
         + span * t * (1.0 - t) * ((1.0 - t) * slopeA - t * slopeB);
}

// Signed distance to one eye, in head object units. `side` is -1 (left) or +1 (right).
static float eyeDistance(float2 p, float side, float blink, float smile, float squint,
                         float scale, float2 offset) {
    float2 center = float2(0.145 * side, -0.065) + offset;
    float2 q = p - center;
    // Slant: outer corners lift a touch, like the reference.
    float a = -0.20 * side;
    q = float2(cos(a) * q.x - sin(a) * q.y, sin(a) * q.x + cos(a) * q.y);

    float open = max(1.0 - blink, 0.0);
    open *= 1.0 - 0.45 * squint;
    float w = 0.064 * scale * (1.0 + 0.30 * (1.0 - open));   // closing eyes stretch into bars
    float h = max(0.056 * scale * open, 0.0075);
    float dEye = sdRoundBox(q, float2(w, h), min(w, h) * 0.98);
    // Half-moon: a flat lower lid when open (the cut slides away as the eye closes).
    dEye = max(dEye, -q.y - h * mix(1.0, 0.45, open));

    float dSmile = sdArc(q + float2(0.0, 0.035 * scale), 0.062 * scale, 0.0085, 1.15);
    return mix(dEye, dSmile, smoothstep(0.0, 1.0, smile));
}

// MARK: - Body (2D)

struct BodyOut {
    float4 position [[position]];
};

vertex BodyOut bodyVertex(uint vid [[vertex_id]]) {
    // One oversized triangle covering the screen.
    float2 p = float2((vid << 1) & 2, vid & 2);
    BodyOut out;
    out.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
    return out;
}

fragment float4 bodyFragment(BodyOut in [[stage_in]], constant PersonaUniforms &u [[buffer(0)]]) {
    // Block space: origin at the persona block's centre, y down, 1 unit = block size.
    float2 p = (in.position.xy - u.canvas.xy) / u.canvas.z;
    float dark = u.look.z;
    float neckX = u.body.x;
    float shift = u.body.y;
    float breath = u.body.z;
    float headY = u.body.w;

    p.y -= breath * 0.004 * smoothstep(headY, 0.15, p.y);

    float2 neckTop = float2(neckX, headY);
    float2 collar = float2(0.070, 0.089);
    float2 shoulder = float2(0.193, 0.282);
    float2 outerEdge = float2(0.310, 0.382);
    float width;
    if (p.y < collar.x) {
        width = profileWidth(p.y, float2(min(headY, collar.x - 0.01), 0.081), collar, 0.0, 0.20);
    } else if (p.y < shoulder.x) {
        width = profileWidth(p.y, collar, shoulder, 0.20, 2.2);
    } else {
        width = profileWidth(p.y, shoulder, outerEdge, 2.2, 0.0);
    }
    // Narrow the hidden end so its corners stay inside even the smallest head.
    width *= mix(0.55, 1.0, smoothstep(headY, headY + 0.085, p.y));
    float bodyCenter = mix(neckX, shift, smoothstep(headY, outerEdge.x, p.y));
    float d = max(abs(p.x - bodyCenter) - width, headY - p.y);
    float soft = mix(0.002, 0.040, smoothstep(0.22, 0.46, p.y)) + u.canvas.w;
    float alpha = 1.0 - smoothstep(-soft, soft, d);
    // The lower corners dissolve first, leaving a shallow curved base.
    float fadeY = p.y + 0.045 * pow(saturate(abs(p.x - bodyCenter) / width), 2.0);
    alpha *= 1.0 - smoothstep(0.275, 0.51, fadeY);
    if (alpha <= 0.001) discard_fragment();

    float side = abs(p.x - shift);
    float neckness = 1.0 - smoothstep(0.03, 0.14, abs(p.x - mix(neckX, shift, smoothstep(neckTop.y, 0.2, p.y))));

    // Light: orange neck with a yellow throat, lavender shoulders, cool mint/blue haze below.
    float3 light = float3(1.00, 0.56, 0.22);
    light = mix(light, float3(1.00, 0.78, 0.25), (1.0 - smoothstep(neckTop.y + 0.085, neckTop.y + 0.205, p.y)) * neckness);
    light = mix(light, float3(0.96, 0.50, 0.48), smoothstep(0.14, 0.28, p.y) * 0.6);
    light = mix(light, float3(0.66, 0.52, 0.90), smoothstep(0.05, 0.22, side) * smoothstep(0.10, 0.22, p.y));
    float lower = smoothstep(0.20, 0.40, p.y);
    float3 haze = mix(float3(0.62, 0.68, 0.95), float3(0.72, 0.90, 0.84), smoothstep(-0.25, 0.20, p.x - shift));
    light = mix(light, haze, lower * 0.9);

    // Dark: deep blue body lit from a white-hot throat.
    float3 darkC = float3(0.05, 0.18, 0.85);
    float throat = exp(-pow(length((p - float2(mix(neckX, shift, 0.5), 0.14)) * float2(1.6, 1.0)) / 0.14, 2.0));
    darkC = mix(darkC, float3(0.12, 0.34, 1.0), (1.0 - smoothstep(0.05, 0.30, side)) * 0.8);
    darkC = mix(darkC, float3(0.88, 0.94, 1.0), saturate(throat * (0.85 + 0.4 * u.eyes.w)));
    darkC *= mix(1.0, 0.35, lower);

    float3 color = mix(light, darkC, dark);
    return float4(color * alpha, alpha);   // premultiplied
}

// MARK: - Head (3D)

struct HeadIn {
    float3 position [[attribute(0)]];
    float3 normal [[attribute(1)]];
};

struct HeadOut {
    float4 position [[position]];
    float3 object;
    float3 normal;   // world space
    float3 world;
};

vertex HeadOut headVertex(HeadIn in [[stage_in]], constant PersonaUniforms &u [[buffer(1)]]) {
    float4 world = u.model * float4(in.position, 1.0);
    HeadOut out;
    out.position = u.viewProjection * world;
    out.object = in.position;
    out.normal = normalize((u.model * float4(in.normal, 0.0)).xyz);
    out.world = world.xyz;
    return out;
}

fragment float4 headFragment(HeadOut in [[stage_in]], constant PersonaUniforms &u [[buffer(0)]],
                             constant float3 &cameraPosition [[buffer(1)]]) {
    float3 n = normalize(in.normal);
    float3 v = normalize(cameraPosition - in.world);
    float facing = saturate(dot(n, v));
    float dark = u.look.z;

    // Height on the head, -1 at the chin, +1 at the crown.
    float t = clamp((in.object.y + 0.03) / 0.59, -1.0, 1.0);
    float side = in.object.x / 0.41;
    float3 light = headLight(t + side * 0.06);
    float3 darkC = headDark(t);
    float3 color = mix(light, darkC, dark);

    // Optional shading (the reference runs it at 0: a flat, emissive look).
    float3 L = normalize(float3(-0.4, 0.8, 0.6));
    float lambert = 0.55 + 0.45 * saturate(dot(n, L));
    color *= mix(1.0, lambert, u.look.y);

    // Dark mode: a faint sheen along the silhouette.
    float rim = 1.0 - facing;
    color += dark * float3(0.25, 0.40, 1.0) * pow(rim, 3.0) * 0.6;

    // Eyes: flat glowing shapes painted on the face plane.
    float2 p = in.object.xy;
    float onFace = smoothstep(0.18, 0.32, in.object.z);
    float blinkL = u.eyes.x, blinkR = u.eyes.y, smile = u.eyes.z, glow = u.eyes.w;
    float scale = u.look.w;
    float2 offset = u.gaze.xy * float2(0.030, 0.020);
    float dL = eyeDistance(p, -1.0, blinkL, smile, u.gaze.w, scale, offset);
    float dR = eyeDistance(p, 1.0, blinkR, smile, u.gaze.w, scale, offset);
    float de = min(dL, dR);
    float aa = max(fwidth(de), 1e-4) * 0.9;
    float core = (1.0 - smoothstep(-aa, aa, de)) * onFace;
    float width = 0.006 + u.look.x * 0.045;
    float halo = glow * exp(-max(de, 0.0) / width) * onFace;

    float3 haloColor = mix(float3(1.0, 0.93, 0.86), float3(0.80, 0.90, 1.0), dark);
    color = mix(color, haloColor, saturate(halo * 0.85));
    color = mix(color, float3(1.0), core);

    // Soft silhouette: the edge melts into the background, like the blurred reference.
    float alpha = smoothstep(0.0, 0.18, facing);
    return float4(color * alpha, alpha);
}
