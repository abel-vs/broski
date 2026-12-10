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
    float4 shade;             // gradient centre y, gradient half height, face plane z, style (0 Broski, 1 piece)
    float4 eyeA;              // piece left eye: centre xyz (object units), half width
    float4 eyeB;              // piece right eye: centre xyz, half height
    float4 eyeNormalA;        // left eye surface normal
    float4 eyeNormalB;        // right eye surface normal
    float4 piece;             // block units per object unit, profile count, profile top y, rim sag
    float4 stem;              // piece base y (block), stem bottom, stem top (object heights), eye startle
    float4 spine;             // side bend (rad), eyes on body (0/1), body height of head origin, unused
    float4 style;             // look (0 gradient, 1 classic), outline width (block), outline width (head object units), comic (0/1)
    float4 palette[5];        // gradient stops, chin/collar → crown, already mixed for light/dark
    float4 flow;              // speech flow phase (stops), flow amount 0…1, sunset (1: hand-tuned colours), unused
    float4 glow;              // classic head glow: strength (0 off), light mode (1: tint ivory), head radius² (block), unused
    float4 glowDots[7];       // the glow's lights, block xy
    float4 glowColors[7];     // their colours (linear, pre-scaled)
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

// Signed distance to one chess-piece eye: an upright pill on the surface facing `n`, squashing into
// a bar as it blinks. `gate` fades the eye out away from its surface, so it never paints through
// to the other side of the head (the knight's far eye).
static float pillShape(float2 q, float2 eyeHalf, float blink, float smile, float squint,
                       float scale, float startle);

static float pillEyeDistance(float3 object, float3 center, float3 n, float2 eyeHalf,
                             float blink, float smile, float squint, float scale, float startle,
                             float2 offset, thread float &gate) {
    float3 right = normalize(cross(float3(0.0, 1.0, 0.0), n));
    float3 up = cross(n, right);
    float3 d = object - center;
    gate = 1.0 - smoothstep(0.14, 0.22, abs(dot(d, n)));
    return pillShape(float2(dot(d, right), dot(d, up)) - offset, eyeHalf, blink, smile, squint, scale, startle);
}

// The pill itself, in its own plane (`q` from the eye centre, object units).
static float pillShape(float2 q, float2 eyeHalf, float blink, float smile, float squint,
                       float scale, float startle) {
    float open = max(1.0 - blink, 0.0) * (1.0 - 0.45 * squint);
    float w = eyeHalf.x * scale * startle * (1.0 + 0.25 * (1.0 - open));
    float h = max(eyeHalf.y * scale * open, eyeHalf.x * 0.16);
    float dEye = sdRoundBox(q, float2(w, h), min(w, h) * 0.98);

    float dSmile = sdArc(q + float2(0.0, 0.8 * eyeHalf.x * scale), 1.35 * eyeHalf.x * scale,
                         0.24 * eyeHalf.x, 1.15);
    return mix(dEye, dSmile, smoothstep(0.0, 1.0, smile));
}

// MARK: - Palettes

// A position `s` along the palette: 0 is the first stop, 4 the last.
static float3 paletteRamp(constant PersonaUniforms &u, float s) {
    s = clamp(s, 0.0, 4.0);
    int i = min(int(s), 3);
    float f = s - float(i);
    return mix(u.palette[i].rgb, u.palette[i + 1].rgb, f * f * (3.0 - 2.0 * f));
}

// The same, wrapping from the last stop back to the first, so the colours can flow forever.
static float3 paletteCycle(constant PersonaUniforms &u, float s) {
    s = s - 5.0 * floor(s / 5.0);
    int i = int(s);
    int j = (i + 1) % 5;
    float f = s - float(i);
    return mix(u.palette[i].rgb, u.palette[j].rgb, f * f * (3.0 - 2.0 * f));
}

// While talking, the palette flows through the whole figure in screen space (`p` in block units,
// shared by head and body so they move as one): bands drifting upward, gently warped.
static float3 speechFlow(float3 color, float2 p, constant PersonaUniforms &u) {
    float amount = u.flow.y;
    if (amount <= 0.001) return color;
    float phase = u.flow.x;
    float s = 2.0 - p.y * 5.0 - phase
            + 0.55 * sin(p.x * 7.0 + phase * 1.7)
            + 0.35 * sin(p.y * 6.0 - phase * 1.3 + p.x * 3.0);
    return mix(color, paletteCycle(u, s), amount);
}

// MARK: - Looks

// Classic: a plain chess piece. Ivory in light mode, charcoal in dark mode (the Cody renders' tones).
constant float3 kIvory = float3(0.96, 0.94, 0.89);
constant float3 kCharcoal = float3(0.15, 0.16, 0.18);

// Comic: ink lines, black on the light canvas and white on the dark one.
static float3 inkColor(float dark) { return mix(float3(0.07, 0.06, 0.09), float3(0.97, 0.97, 0.98), dark); }

// Comic is a toggle on top of either look: ink lines and cel shading.
static bool isComic(constant PersonaUniforms &u) { return u.style.w > 0.5; }

// Shades a surface for the current look. `color` is the gradient colour, `n` the normal, `v` the
// direction to the camera, `shading` the tuning panel's shading amount (gradient look only).
static float3 styleSurface(float3 color, float3 n, float3 v, float dark, int look, float shading, bool comic) {
    float3 L = normalize(float3(-0.4, 0.8, 0.6));
    float3 H = normalize(L + v);
    float ndl = dot(n, L);
    if (comic) {
        // Cel shading: one hard shadow step and a small hard glint, over the gradient or the plain piece.
        float3 base = look == 1 ? mix(kIvory, kCharcoal * 1.25, dark) : color;
        float fw = max(fwidth(ndl), 1e-4);
        float band = mix(0.78, 1.0, smoothstep(0.12 - fw, 0.12 + fw, ndl));
        float nh = dot(n, H);
        float fh = max(fwidth(nh), 1e-4);
        return base * band + smoothstep(0.985 - fh, 0.985 + fh, nh) * 0.20;
    }
    if (look == 1) {
        float3 base = mix(kIvory, kCharcoal, dark);
        // Porcelain by day (bright, softly shaded), charcoal at night (deeper shading).
        float ambient = mix(0.64, 0.42, dark);
        float3 c = base * (ambient + (1.0 - ambient) * saturate(ndl * 0.8 + 0.2));
        c += pow(saturate(dot(n, H)), 36.0) * mix(0.20, 0.28, dark);
        // A cool rim light so the charcoal piece still reads against black.
        c += dark * float3(0.50, 0.58, 0.72) * pow(1.0 - saturate(dot(n, v)), 3.0) * 0.55;
        return c;
    }
    return color * mix(1.0, 0.55 + 0.45 * saturate(ndl), shading);
}

// Classic head glow (the Cody chess pieces' frosted glass): coloured lights drifting inside the
// head, sampled in block space by head and body alike so the colours swirl in the head and fade out
// down the body with no seam. Two terms per light: a tight core so each reads as its own colour, and
// a broad low wash that carries the gradient onto the body. Done in linear light, as in three.js.
static float3 srgbToLinear(float3 c) { return select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045); }
static float3 linearToSrgb(float3 c) { return select(1.055 * pow(c, 1.0 / 2.4) - 0.055, c * 12.92, c <= 0.0031308); }

static float3 headGlow(float3 color, float2 p, constant PersonaUniforms &u) {
    if (u.glow.x <= 0.0005) return color;
    float3 sum = 0.0;
    for (int i = 0; i < 7; i++) {
        float2 d = p - u.glowDots[i].xy;
        float d2 = dot(d, d) / u.glow.z;   // in head radii²
        sum += u.glowColors[i].rgb * (exp(-d2 / 0.32) * 1.1 + exp(-d2 / 2.6) * 0.24);
    }
    sum *= u.glow.x;
    float peak = max(sum.r, max(sum.g, sum.b));
    float3 hue = sum / max(peak, 1e-4);
    if (u.glow.y > 0.5) {
        // Light mode: adding light to ivory washes out and multiplying muddies it, so tint the
        // ivory toward the glow's own vivid colour instead, keeping the surface's shading.
        float3 tint = linearToSrgb(mix(hue, hue * hue, 0.35));
        float shade = clamp(dot(color, float3(0.299, 0.587, 0.114)) / dot(kIvory, float3(0.299, 0.587, 0.114)), 0.35, 1.25);
        float w = 0.96 * smoothstep(0.0, 0.4, peak);
        // Blend in linear light (lighter, cleaner midtones than an sRGB mix, so the fade down the
        // body stays pastel instead of going grey), with a little lift: the piece is lit from inside.
        float3 lit = srgbToLinear(saturate(mix(tint, float3(1.0), 0.12) * shade * 1.08));
        float3 c = linearToSrgb(mix(srgbToLinear(saturate(color)), lit, w));
        return c + tint * 0.15 * smoothstep(0.6, 1.6, peak);   // the lights' cores glow a touch
    }
    // Dark mode: the charcoal emits it. A brighter glow gets richer, not whiter.
    float3 c = srgbToLinear(saturate(color));
    float3 rich = mix(hue, hue * hue, min(peak, 1.0) * 0.7);
    c += rich * 0.85 * (1.0 - exp(-peak / 0.85));
    return linearToSrgb(max(c, 0.0));
}

// Eyes are always white: sticker eyes (ink ring) in comic, otherwise the gradient look's glowing ones.
static int eyeLook(int look, constant PersonaUniforms &u) { return isComic(u) ? 2 : 0; }

// Paints eyes for the current look, from the distance `de` to the nearest eye (object units).
static float3 styleEyes(float3 color, float de, float mask, float glow, float glowWidth, float dark, int look) {
    float aa = max(fwidth(de), 1e-4) * 0.9;
    float core = (1.0 - smoothstep(-aa, aa, de)) * mask;
    float halo = glow * exp(-max(de, 0.0) / glowWidth) * mask;
    if (look == 1) {
        // Painted eyes: dark on ivory, light on charcoal (with a faint glow at night).
        color += dark * float3(0.80, 0.88, 1.0) * halo * 0.25;
        return mix(color, mix(float3(0.07, 0.07, 0.08), float3(0.93, 0.93, 0.90), dark), core);
    }
    if (look == 2) {
        // Sticker eyes: white with an ink ring.
        float ring = (1.0 - smoothstep(-aa, aa, de - 0.011)) * mask;
        color = mix(color, float3(0.07, 0.06, 0.09), ring);
        return mix(color, float3(1.0), core);
    }
    float3 haloColor = mix(float3(1.0, 0.93, 0.86), float3(0.80, 0.90, 1.0), dark);
    color = mix(color, haloColor, saturate(halo * 0.85));
    return mix(color, float3(1.0), core);
}

// The comic look's ink line along the inside of a 2D silhouette (`d` < 0 inside, block units).
static float3 inkEdge(float3 color, float d, constant PersonaUniforms &u) {
    if (!isComic(u)) return color;
    float w = u.style.y, aa = u.canvas.w;
    return mix(color, inkColor(u.look.z), smoothstep(-w - aa, -w + aa, d));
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

// Height on a piece (object units, 0 at the base, `top` under the head) at block y `py`. The base
// is planted at its resting spot and the collar rides with the head, so the stem between them
// stretches or squashes to span whatever distance the head has moved.
static float pieceHeight(float py, float baseY, float neckY, float top, float s0, float s1, float scale) {
    float above = baseY - py;                                    // block units above the base
    float stemLength = max((baseY - neckY) - (top - s1) * scale - s0 * scale, 0.02 * scale);
    if (above < s0 * scale) return above / scale;
    if (above < s0 * scale + stemLength) return s0 + (above - s0 * scale) / stemLength * (s1 - s0);
    return s1 + (above - s0 * scale - stemLength) / scale;
}

// The central spine's x (block units) at height `y`: straight through the planted base, a
// constant-curvature bend through the stem (offset grows with t²), then straight along the tip's
// tangent through the collar, which rides with the head. Normalised so the top lands on the neck.
static float spineCenter(float y, float shift, float neckX, float top, float s0, float s1) {
    float stemSpan = max(s1 - s0, 1e-4);
    float reach = stemSpan * 0.5 + max(top - s1, 0.0);
    float t = saturate((y - s0) / stemSpan);
    float along = y <= s1 ? stemSpan * 0.5 * t * t : stemSpan * 0.5 + (y - s1);
    return mix(shift, neckX, saturate(along / max(reach, 1e-4)));
}

// A chess piece's lathe body: its traced profile drawn as a flat silhouette, with Broski's gradient.
static float4 pieceBody(float2 p, constant PersonaUniforms &u, constant float2 *profile) {
    float dark = u.look.z;
    float neckX = u.body.x, shift = u.body.y, neckY = u.body.w;   // breathing arrives as head lift
    float scale = u.piece.x;
    int count = int(u.piece.y);
    float top = u.piece.z;

    // Height on the piece in object units (0 at the base, `top` under the head). The base is planted
    // at its resting spot and the collar rides with the head, so the stem between them stretches or
    // squashes to span whatever distance the head has moved.
    float baseY = u.stem.x, s0 = u.stem.y, s1 = u.stem.z;
    // First pass ignores the cross-sections' tilt; the second tilts each section with the spine
    // (constant curvature: the angle grows through the stem, then holds through the collar).
    float y0 = pieceHeight(p.y, baseY, neckY, top, s0, s1, scale);
    float tilt = u.spine.x * saturate((y0 - s0) / max(s1 - s0, 1e-4));
    float c0 = spineCenter(y0, shift, neckX, top, s0, s1);
    float y = pieceHeight(p.y - (p.x - c0) * sin(tilt), baseY, neckY, top, s0, s1, scale);
    float h = saturate(y / top);

    // Lathe radius at this height (piecewise linear through the traced profile).
    float r = profile[0].y;
    for (int i = 1; i < count; i++) {
        float2 a = profile[i - 1], b = profile[i];
        if (y <= b.x) {
            r = mix(a.y, b.y, saturate((y - a.x) / max(b.x - a.x, 1e-5)));
            break;
        }
        r = b.y;
    }
    float width = r * scale;

    float center = spineCenter(y, shift, neckX, top, s0, s1);
    float dx = p.x - center;
    // The body reaches a little past its top, hidden behind the head, so the soft edges where
    // they meet never let the background show through.
    float d = max(abs(dx) - width, max(y - (top + 0.04), -y) * scale);
    float soft = u.canvas.w + mix(0.0035, 0.0015, smoothstep(0.0, 0.35, h));
    float alpha = 1.0 - smoothstep(-soft, soft, d);
    if (alpha <= 0.001) discard_fragment();

    float side = saturate(abs(dx) / max(width, 1e-4));

    // Light: the head's yellow chin continues as an orange collar, warming to coral down the
    // stem, lavender at the foot and a cool mint/blue haze on the base.
    float3 light = float3(1.00, 0.58, 0.22);
    light = mix(light, float3(1.00, 0.80, 0.28), smoothstep(0.86, 0.99, h) * (1.0 - side * 0.6));
    light = mix(light, float3(0.97, 0.45, 0.43), 1.0 - smoothstep(0.42, 0.80, h));
    light = mix(light, float3(0.80, 0.48, 0.72), 1.0 - smoothstep(0.16, 0.36, h));
    light = mix(light, float3(0.66, 0.52, 0.90), 1.0 - smoothstep(0.08, 0.20, h));
    float3 haze = mix(float3(0.62, 0.68, 0.95), float3(0.72, 0.90, 0.84), smoothstep(-0.6, 0.6, dx / max(width, 1e-4)));
    light = mix(light, haze, (1.0 - smoothstep(0.0, 0.10, h)) * 0.85);
    light = mix(light, float3(0.66, 0.52, 0.90),
              smoothstep(0.55, 1.0, side) * 0.30 * smoothstep(0.1, 0.6, h) * (1.0 - smoothstep(0.78, 0.88, h)));

    // Dark: deep blue, lit from a white-hot collar under the head, fading toward the base.
    float3 darkC = mix(float3(0.05, 0.18, 0.85), float3(0.12, 0.34, 1.0), (1.0 - side) * 0.8);
    float collar = exp(-pow((1.0 - h) / 0.16, 2.0)) * (1.0 - side * 0.5);
    darkC = mix(darkC, float3(0.88, 0.94, 1.0), saturate(collar * (0.75 + 0.4 * u.eyes.w)));
    darkC *= mix(0.40, 1.0, smoothstep(0.0, 0.7, h));

    float3 color = mix(light, darkC, dark);
    if (u.flow.z < 0.5) {
        // Other palettes: the collar picks up below the chin's stop and the colours run down to the
        // crown's stop at the base; at night the base sinks into shadow under a glowing collar.
        color = paletteRamp(u, mix(4.0, 1.0, h));
        color *= mix(mix(0.42, 1.0, smoothstep(0.0, 0.7, h)), 1.0, 1.0 - dark);
        color = mix(color, u.palette[0].rgb, dark * saturate(collar * 0.8));
    }
    color = speechFlow(color, p, u);

    // Shade it as a turned surface, lit like the head, in the current look.
    int look = int(u.style.x + 0.5);
    float nx = clamp(dx / max(width, 1e-4), -1.0, 1.0);
    float3 n = float3(nx, 0.0, sqrt(1.0 - nx * nx));
    color = styleSurface(color, n, float3(0.0, 0.0, 1.0), dark, look, u.look.y, isComic(u));
    if (look == 1) color = headGlow(color, p, u);

    // Eyes on the body (the rook's face on its tower), drawn like the head's glowing pills.
    if (u.spine.y > 0.5) {
        float2 q = float2(dx / scale, y - u.spine.z);
        float2 eyeHalf = float2(u.eyeA.w, u.eyeB.w);
        float2 offset = u.gaze.xy * float2(0.030, 0.020);
        float dA = pillShape(q - u.eyeA.xy - offset, eyeHalf, u.eyes.x, u.eyes.z, u.gaze.w, u.look.w, u.stem.w);
        float dB = pillShape(q - u.eyeB.xy - offset, eyeHalf, u.eyes.y, u.eyes.z, u.gaze.w, u.look.w, u.stem.w);
        color = styleEyes(color, min(dA, dB), 1.0, u.eyes.w, 0.006 + u.look.x * 0.045, dark, eyeLook(look, u));
    }
    color = inkEdge(color, d, u);
    return float4(color * alpha, alpha);   // premultiplied
}

fragment float4 bodyFragment(BodyOut in [[stage_in]], constant PersonaUniforms &u [[buffer(0)]],
                             constant float2 *profile [[buffer(1)]]) {
    // Block space: origin at the persona block's centre, y down, 1 unit = block size.
    float2 p = (in.position.xy - u.canvas.xy) / u.canvas.z;
    if (u.shade.w > 0.5) return pieceBody(p, u, profile);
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
    if (u.flow.z < 0.5) {
        float down = smoothstep(headY, 0.42, p.y);
        color = paletteRamp(u, mix(1.0, 4.0, down) + smoothstep(0.05, 0.25, side) * 0.6 * (1.0 - lower));
        color *= mix(mix(1.0, 0.4, lower), 1.0, 1.0 - dark);
        color = mix(color, u.palette[0].rgb, dark * saturate(throat * 0.9));
    }
    color = speechFlow(color, p, u);
    int look = int(u.style.x + 0.5);
    if (look > 0 || isComic(u)) {
        float nx = clamp((p.x - bodyCenter) / max(width, 1e-4), -1.0, 1.0);
        color = styleSurface(color, float3(nx, 0.0, sqrt(1.0 - nx * nx)), float3(0.0, 0.0, 1.0), dark, look, 0.0, isComic(u));
        if (look == 1) color = headGlow(color, p, u);
        color = inkEdge(color, d, u);
    }
    return float4(color * alpha, alpha);   // premultiplied
}

// Second body pass, drawn only where the head is (stencil): the collar's front rim wraps over the
// bottom of the head. The rim is a smooth arc that meets the collar top at the silhouette edges and
// dips by `rim sag` in the middle, like a ring seen slightly from above, cupping the head.
fragment float4 bodyFrontFragment(BodyOut in [[stage_in]], constant PersonaUniforms &u [[buffer(0)]],
                                  constant float2 *profile [[buffer(1)]]) {
    float2 p = (in.position.xy - u.canvas.xy) / u.canvas.z;
    float scale = u.piece.x;
    int count = int(u.piece.y);
    float halfWidth = profile[count - 1].y * scale;
    float t = saturate(abs(p.x - u.body.x) / halfWidth);
    float rimY = u.body.w + u.piece.w * scale * (1.0 - t * t) + (p.x - u.body.x) * sin(u.spine.x);
    float aa = u.canvas.w * 1.2;
    float cover = smoothstep(rimY - aa, rimY + aa, p.y);
    if (cover <= 0.001) discard_fragment();
    float4 c = pieceBody(p, u, profile) * cover;
    if (isComic(u)) {
        // Ink along the rim where the collar crosses the head.
        float w = u.style.y;
        float band = 1.0 - smoothstep(w - aa, w + aa, p.y - rimY);
        c.rgb = mix(c.rgb, inkColor(u.look.z) * c.a, band);
    }
    return c;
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
    float t = clamp((in.object.y - u.shade.x) / u.shade.y, -1.0, 1.0);
    float side = in.object.x / (u.shade.y * 0.695);
    float3 light = headLight(t + side * 0.06);
    float3 darkC = headDark(t);
    float3 color = mix(light, darkC, dark);
    if (u.flow.z < 0.5) color = paletteRamp(u, (t + side * 0.06 + 1.0) * 2.0);
    color = speechFlow(color, (in.position.xy - u.canvas.xy) / u.canvas.z, u);
    int look = int(u.style.x + 0.5);

    // Shading: optional for the gradient (the reference runs it at 0: a flat, emissive look).
    color = styleSurface(color, n, v, dark, look, u.look.y, isComic(u));
    if (look == 1) color = headGlow(color, (in.position.xy - u.canvas.xy) / u.canvas.z, u);

    // Gradient, dark mode: a faint sheen along the silhouette.
    if (look == 0 && !isComic(u)) color += dark * float3(0.25, 0.40, 1.0) * pow(1.0 - facing, 3.0) * 0.6;

    // Eyes: flat glowing shapes painted on the face plane.
    float2 p = in.object.xy;
    float onFace = smoothstep(u.shade.z - 0.18, u.shade.z - 0.04, in.object.z);
    float blinkL = u.eyes.x, blinkR = u.eyes.y, smile = u.eyes.z, glow = u.eyes.w;
    float scale = u.look.w;
    float2 offset = u.gaze.xy * float2(0.030, 0.020);
    float width = 0.006 + u.look.x * 0.045;
    float de = 1.0, mask = 0.0;
    if (u.spine.y > 0.5) {
        // This piece's eyes are on its body.
    } else if (u.shade.w > 0.5) {
        // Chess pieces: each pill sits on its own patch of the surface.
        float2 eyeHalf = float2(u.eyeA.w, u.eyeB.w);
        float gA, gB;
        float dA = pillEyeDistance(in.object, u.eyeA.xyz, u.eyeNormalA.xyz, eyeHalf, blinkL, smile,
                                   u.gaze.w, scale, u.stem.w, offset, gA);
        float dB = pillEyeDistance(in.object, u.eyeB.xyz, u.eyeNormalB.xyz, eyeHalf, blinkR, smile,
                                   u.gaze.w, scale, u.stem.w, offset, gB);
        // Take the nearer eye among those whose surface this is (the knight's two eyes are on opposite
        // sides of its head), using the raw distance so its anti-aliasing stays tight.
        bool useA = gA >= 0.5 && (dA < dB || gB < 0.5);
        de = useA ? dA : dB;
        mask = useA ? gA : gB;
    } else {
        de = min(eyeDistance(p, -1.0, blinkL, smile, u.gaze.w, scale, offset),
                 eyeDistance(p, 1.0, blinkR, smile, u.gaze.w, scale, offset));
        mask = onFace;
    }
    color = styleEyes(color, de, mask, glow, width, dark, eyeLook(look, u));

    // Gradient: a soft silhouette that melts into the background, like the blurred reference.
    // Classic and comic stay crisp (comic gets its ink from the outline pass).
    float alpha = look == 0 && !isComic(u) ? smoothstep(0.0, 0.18, facing) : 1.0;
    return float4(color * alpha, alpha);
}

// MARK: - Comic outline (3D)

struct OutlineOut {
    float4 position [[position]];
};

// The head pushed out along its normals and drawn back faces only, in ink: an "inverted hull"
// that shows as a line around the head's silhouette (and over the body where they meet).
vertex OutlineOut outlineVertex(HeadIn in [[stage_in]], constant PersonaUniforms &u [[buffer(1)]]) {
    OutlineOut out;
    float3 p = in.position + normalize(in.normal) * u.style.z;
    out.position = u.viewProjection * (u.model * float4(p, 1.0));
    return out;
}

fragment float4 outlineFragment(OutlineOut in [[stage_in]], constant PersonaUniforms &u [[buffer(0)]]) {
    return float4(inkColor(u.look.z), 1.0);
}
