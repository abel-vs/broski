# Broski

Broski is a persona for iPhone, iPad, and Mac. Portrait mode frames the animated 3D head
and soft shoulder silhouette. Full-body mode pulls back to show a sculpted male figure
with the same expressive head. Both views use warm gradients in light mode and a blue glow in dark mode.

```sh
bun broski:ios     # newest iPhone Pro simulator   (SIM="iPhone 17" bun broski:ios)
bun broski:ipad    # iPad Pro 13-inch simulator
bun broski:mac     # native Mac app
bun head           # re-sculpt Head.usdz (scripts/make-head.swift → usdzip)
bun asc:create     # register com.joeblau.broski + App Store Connect record (joeblaudev, team K78G42H4U2)
```

## Layout

- `Packages/BroskiPersona`: the reusable persona. Drop `PersonaView(engine:)` into any SwiftUI app.
  - `Resources/Head.usdz`: the head mesh (Quick Look shows the baked light gradient)
  - `Resources/MaleBody.usdz`: full-body mesh. Regenerate with `python3 scripts/make-body.py` on macOS using NumPy, SciPy, scikit-image, and the USD command-line tools.
  - `Shaders.metal`: full-body lighting, head gradient, soft silhouette, SDF eyes (blink/wink/smile/squint/glow), 2D body
  - `PersonaEngine`: springs, idle life (breathing, blinks, saccades, wander), attention, gesture clips
  - `PersonaGesture`: blink, double blink, wink L/R, smile, tilt, nod, shake, look around,
    surprised, squint, think, listen, sleep/wake
  - `FaceAttention`: opt-in front-camera face tracking (Vision, on-device) for eye contact
- `App/`: the Broski app: gesture bar, tuning inspector (Rive-style inputs + joystick), Mac menu.

## Interaction

- Pointer hover (Mac, iPad trackpad) or finger drag: Broski follows you; eyes lead, head follows, body trails.
- Tap the head: a playful reaction. Tap elsewhere: Broski looks there. Double-tap: wink. Long-press: listen.
- Tap the stage on iPhone or iPad to reveal the top controls. The figure button switches between portrait and full body. On Mac, use the same button in the toolbar. Broski remembers the selected view.
- Eye button: camera eye contact. Slider button: live rig tuning.
- Mac: every gesture is in the **Broski** menu with a single-key shortcut (B, D, Q, W, S, T, N, H, L, O, X, K, E, Z).
- Debug: launch with `-BroskiGesture smile` to play a gesture on start.
