#include <metal_stdlib>
using namespace metal;

// Must match `PersonaUniforms` in Renderer.swift (all 16-byte aligned members).
struct PersonaUniforms {
    float4x4 viewProjection;  // camera, with the head's screen offset folded in
    float4x4 model;           // head pose (rotation + translation + scale)
    float4 eyes;              // lEyeBlink, rEyeBlink, smileEyes, glow
    float4 look;              // glowWidth, shading, dark (0…1), eyeScale
    float4 gaze;              // eyeOffset.x, eyeOffset.y, time, squint
    float4 body;              // unused, bodyShift.x, breath, unused
    float4 canvas;            // block center x, block center y (px), block size u (px), pixel scale
    float4 mouth;             // open, wide (ee), round (oo), smile
    float4 shoulders;         // left raise, right raise (-1 slump … 1 shrug), width (-hunch … +open), unused
    float4 framing;           // x: portrait (0) to full body (1), y: Adam (0) to Eve (1)
    float4 neck;              // head rotation as axis (xyz) and angle (w), bent along the neck
    float4 neckShift;         // unused, lift, lean, unused: carried up the neck to the head
};

// Mirrors NeckArc in Renderer.swift.
constant float neckBase = -1.20;
constant float neckTop = -0.66;
constant float neckZ = -0.06;

static float3 rotateAbout(float3 v, float3 a, float angle) {
    float c = cos(angle), s = sin(angle);
    return v * c + cross(a, v) * s + a * dot(a, v) * (1.0 - c);
}

static float3 neckOffset(float3 a, float angle, float s) {
    if (angle < 1e-4) return float3(0);
    float3 up = float3(0, 1, 0);
    float sx = sin(angle * s) / angle, cx = (1.0 - cos(angle * s)) / angle;
    float3 along = up * sx + cross(a, up) * cx + a * dot(a, up) * (s - sx);
    return (neckTop - neckBase) * (along - up * s);
}

// MARK: - Palettes
//
// All colours are Display P3 (gamma-encoded), rendered into a P3-tagged 10-bit surface. They were
// converted from the original sRGB palette and pushed ~25% further in chroma to use the wider gamut.

static float3 ramp(float t, float3 c0, float t0, float3 c1, float t1) {
    return mix(c0, c1, smoothstep(t0, t1, t));
}

// Head colour by height on the head (t = -1 chin … +1 crown).
static float3 headLight(float t) {
    float3 c = float3(1.000, 0.865, 0.000);                               // chin yellow
    c = ramp(t, c, -1.00, float3(0.994, 0.577, 0.000), -0.55);             // orange
    c = ramp(t, c, -0.55, float3(0.960, 0.364, 0.401), -0.05);             // coral / red
    c = ramp(t, c, -0.05, float3(0.850, 0.385, 0.603), 0.45);              // pink
    c = ramp(t, c, 0.45, float3(0.621, 0.520, 0.899), 1.00);               // lavender crown
    return c;
}

static float3 headDark(float t) {
    float3 c = float3(0.860, 0.929, 1.000);                               // white-hot chin
    c = ramp(t, c, -1.00, float3(0.347, 0.571, 1.000), -0.55);
    c = ramp(t, c, -0.55, float3(0.090, 0.357, 1.000), 0.10);
    c = ramp(t, c, 0.10, float3(0.000, 0.201, 0.965), 1.00);               // deep blue crown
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

// Signed distance to the mouth, in head object units.
// Closed: invisible (see mouthLevel). Barely open: a short soft line. Open: the jaw drops and the shape grows taller. Wide: the corners pull
// out ("ee"). Round: it pinches into a small "o" ("oo", "w"). Smile: the corners curl up.
static float mouthDistance(float2 p, float4 m) {
    float open = m.x, wide = m.y, round = m.z, smile = m.w;
    float2 c = float2(0.0, -0.335 - 0.022 * open);         // jaw drop moves it down a touch
    float2 q = p - c;
    q.y -= (smile * 5.0 - open * 1.2) * q.x * q.x;          // smile curls corners up
    float w = 0.056 * (1.0 + 0.50 * wide - 0.50 * round) + 0.010 * open;
    float h = 0.0050 + 0.062 * open * (1.0 - 0.35 * wide);
    // Rounding pulls width towards height: an "o".
    float target = max(h, 0.024 * round);
    w = mix(w, target + 0.004, round * 0.85);
    h = mix(h, max(h, target), round);
    return sdRoundBox(q, float2(w, h), min(w, h));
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
    color += dark * float3(0.213, 0.378, 1.000) * pow(rim, 3.0) * 0.6;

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

    float3 haloColor = mix(float3(0.999, 0.930, 0.849), float3(0.800, 0.899, 1.000), dark);
    // Mouth: same glowing cut-out language as the eyes, brighter as it opens.
    float onMouth = smoothstep(0.14, 0.26, in.object.z);
    float dm = mouthDistance(p, u.mouth);
    float aam = max(fwidth(dm), 1e-4) * 0.9;
    // Fully closed means gone: no resting line. It fades in as the lips part, round or spread,
    // and is at full brightness by a small opening.
    float mouthLevel = smoothstep(0.0, 0.12, u.mouth.x * 1.6 + u.mouth.z * 0.6 + u.mouth.y * 0.35);
    float mouthCore = (1.0 - smoothstep(-aam, aam, dm)) * onMouth * mouthLevel;
    float mouthHalo = glow * exp(-max(dm, 0.0) / width) * onMouth * mouthLevel * 0.8;
    core = max(core, mouthCore);
    halo = max(halo, mouthHalo);

    color = mix(color, haloColor, saturate(halo * 0.85));
    color = mix(color, float3(1.0), core);

    // Soft silhouette: the edge melts into the background, like the blurred reference.
    float alpha = smoothstep(0.0, 0.18, facing);
    return float4(color * alpha, alpha);
}

// MARK: - Full-body mesh

// Adam and Eve share one topology: each vertex carries both shapes, blended by framing.y.
struct FigureIn {
    float3 adam [[attribute(0)]];
    float3 adamNormal [[attribute(1)]];
    float3 eve [[attribute(2)]];
    float3 eveNormal [[attribute(3)]];
};

vertex HeadOut figureVertex(FigureIn in [[stage_in]], constant PersonaUniforms &u [[buffer(1)]]) {
    float morph = u.framing.y;
    float3 rest = mix(in.adam, in.eve, morph);
    float3 restNormal = normalize(mix(in.adamNormal, in.eveNormal, morph));
    float3 p = rest;
    // Weight the shoulder pose into the upper arms and chest, keeping each sole planted.
    float torso = smoothstep(-4.6, -1.4, p.y);
    float shoulder = smoothstep(0.24, 1.08, abs(p.x)) * smoothstep(-4.3, -1.7, p.y);
    float raise = mix(u.shoulders.x, u.shoulders.y, smoothstep(-0.05, 0.05, p.x));
    p.y += shoulder * raise * 0.23;
    p.x *= 1.0 + shoulder * u.shoulders.z * 0.085;
    p.x += u.body.y * 1.5 * torso;
    // Expand and lift the rib cage on the inhale. Carry the outer arms with the ribs
    // so the deltoid/armpit junction stays continuous; keep the hips and neck anchored.
    float ribs = smoothstep(-3.5, -2.0, p.y) * (1.0 - smoothstep(-1.42, -0.76, p.y));
    p.x *= 1.0 + u.body.z * 0.020 * ribs;
    p.y += u.body.z * 0.040 * ribs;
    p.z += u.body.z * 0.038 * ribs;
    // The neck bends as an arc: each section turns by its share of the head's rotation about the
    // spine, and the spine itself curves, so the column meets the head without shearing.
    float s = saturate((rest.y - neckBase) / (neckTop - neckBase));
    float turn = u.neck.w * s;
    float3 spine = float3(0, mix(neckBase, neckTop, s), neckZ);
    float3 local = rest - spine;
    p += neckOffset(u.neck.xyz, u.neck.w, s) + rotateAbout(local, u.neck.xyz, turn) - local
        + u.neckShift.xyz * s;

    HeadOut out;
    out.position = u.viewProjection * float4(p, 1);
    out.object = rest;
    out.world = p;
    out.normal = normalize(rotateAbout(restNormal, u.neck.xyz, turn));
    return out;
}

fragment float4 figureFragment(HeadOut in [[stage_in]], constant PersonaUniforms &u [[buffer(0)]],
                               constant float3 &cameraPosition [[buffer(1)]]) {
    float3 n = normalize(in.normal);
    float3 v = normalize(cameraPosition - in.world);
    float3 key = normalize(float3(-0.65, 0.50, 0.62));
    float diffuse = 0.5 + 0.5 * dot(n, key);
    float edge = pow(1.0 - saturate(dot(n, v)), 3.0);
    float down = -in.object.y;
    float side = abs(in.object.x);

    // Continue the portrait's yellow throat, orange chest, lavender shoulders and mint haze.
    float3 sun = float3(0.999, 0.783, 0.015);
    float3 coral = float3(0.967, 0.448, 0.405);
    float3 violet = float3(0.645, 0.502, 0.935);
    float3 mint = float3(0.554, 0.856, 0.843);
    float3 day = mix(sun, float3(0.994, 0.558, 0.035), smoothstep(0.5, 1.2, down));
    day = mix(day, coral, smoothstep(1.15, 2.9, down));
    day = mix(day, violet, max(smoothstep(2.35, 4.35, down), smoothstep(0.45, 1.28, side)));
    day = mix(day, mint, smoothstep(4.4, 8.35, down) * 0.9);
    day = mix(day, float3(0.98, 0.91, 0.94), 0.11 * diffuse * diffuse);
    // The pale chin illuminates the throat and fades into the cobalt torso.
    float3 night = mix(float3(0.065, 0.34, 0.98), float3(0.018, 0.17, 0.79),
                       smoothstep(1.0, 6.8, down));
    night += float3(0.10, 0.18, 0.09) * diffuse * diffuse;
    float throat = exp(-pow((down - 0.52) / 0.80, 2.0) - pow(side / 0.43, 2.0));
    night = mix(night, float3(0.80, 0.90, 1.00), throat * 0.86);
    night += float3(0.09, 0.15, 0.26) * edge;

    // Let the gradient carry the surface, with gentle form shading that follows the head control.
    float3 color = mix(day, night, u.look.z);
    float shade = mix(0.32, 0.48, u.look.y);
    color *= 1.0 - shade * (1.0 - diffuse);
    // Portrait framing shows the same figure cropped to the head and upper chest; below the
    // collarbones it melts into the haze of the reference instead of ending at the frame edge.
    float haze = (1.0 - u.framing.x) * smoothstep(1.45, 2.55, down);
    color = mix(color, mix(mint, float3(0.02, 0.12, 0.62), u.look.z), haze * 0.55);
    float alpha = 1.0 - haze;
    return float4(color * alpha, alpha);
}
