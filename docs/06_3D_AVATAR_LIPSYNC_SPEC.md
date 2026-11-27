# 06 — 3D Schoolboy Avatar & Lip-Sync Spec (Blender -> Flutter)

**Status: ACTIVE SPEC, PLANNED FEATURE — not implemented.** No avatar asset exists, `thermion_flutter` is not a
dependency, and `GET /v1/avatar/config` currently answers `503 {"error":"Avatar storage unavailable"}` because R2 is not
bound. `avatarUrl`/`sha256` serving, `.glb` caching and lip-sync are all future work. Keep this document as the target
spec; treat every step below as unbuilt. Because there is also no TTS, `audioUrl` in chat/voice/vision responses is always
`null`, so there is no audio to drive `jawOpen` from. See [`05_API_SPEC.md`](05_API_SPEC.md) §2.9.

## 1. Blender Export Checklist
- **Polycount:** 15,000–25,000 triangles max (smooth 60 FPS on mid-range Android).
- **Textures:** Max 1024x1024, packed as JPEG/WebP.
- **Skeletal Animations:**
  - `Idle` (gentle breathing, friendly posture)
  - `Listening` (slight attentive head tilt/nod)
  - `Talking` (subtle natural hand/head motion)
  - `Praying` (gentle respectful head bow / hands folded — great for "Pray Together" mode!)
- **Face Shape Keys (Morph Targets):**
  - `jawOpen` (primary lip-sync driver)
  - `mouthSmile` (warm greeting / hopeful mood)
  - `mouthFunnel` (rounded vowel accent)
  - `browInnerUp` (empathetic look when user shares pain/anxiety)
  - `eyeBlinkLeft` & `eyeBlinkRight` (automatic blinking + closed eyes during `Praying`!)
- **Export:** glTF Binary (`.glb`), Apply Modifiers, **Draco Compression ON**, target **3–8 MB**.

## 2. Flutter Integration (`thermion_flutter`)
1. Run once: `flutter config --enable-native-assets`
2. Host `schoolboy_v1.glb` on **Cloudflare R2** ($0 download bandwidth).
3. Download & verify `sha256` on first open into `getApplicationSupportDirectory()`.
4. Map `avatarExpression` from API (`calm`, `happy`, `empathetic`, `thoughtful`, `praying`) smoothly to morph targets via linear interpolation (`lerp`).
5. While `just_audio` plays the reply/prayer audio, drive `jawOpen` (`0.0–0.75`) from a smoothed audio amplitude envelope at 30–60 FPS, and blink every 3–5 seconds when not praying.
