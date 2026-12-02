# Live call voice previews (authentic samples only)

The Profile voice picker plays one short, fixed line in each Live call voice.
Pre-recorded previews must be **recorded from the actual Gemini Live prebuilt voice** (the
same voice id the Worker applies). Re-encoding the same recording is fine; substituting another voice or synthesizer (such as device text-to-speech) is not, because the picker would then claim a voice it is not playing.

Until a file is present, that voice's Play button shows "Preview not available
yet" and nothing plays. The microphone and Live Call are never started for a
preview.

The six lossless WAV masters live in `tool/voice_previews_master/` and were generated locally from the named Gemini Live voices using the fixed line below, then encoded to AAC `.m4a` for bundling.

## Files

| Voice id (`lib/core/live_call/live_call_voice.dart`) | Asset path |
| --- | --- |
| Sulafat (Warm, default) | `assets/voices/Sulafat.m4a` |
| Achernar (Soft) | `assets/voices/Achernar.m4a` |
| Vindemiatrix (Gentle) | `assets/voices/Vindemiatrix.m4a` |
| Callirrhoe (Easy-going) | `assets/voices/Callirrhoe.m4a` |
| Aoede (Breezy) | `assets/voices/Aoede.m4a` |
| Charon (Informative) | `assets/voices/Charon.m4a` |

Format: Bundled files are AAC-LC `.m4a`, 64 kbps, mono, 24 kHz, 3–5 seconds, encoded from the lossless WAV masters (PCM16, 24 kHz, mono, peak normalized to about -3 dBFS, no music or effects) in `tool/voice_previews_master/` using:

```sh
afconvert -f m4af -d aac -b 64000 "tool/voice_previews_master/<Voice>.wav" "assets/voices/<Voice>.m4a"
```

Gemini Live audio output is already 24 kHz mono PCM16, so a captured reply can be wrapped in a WAV header unchanged before encoding.

Line (identical for every voice):

> "Peace be with you. I'm here whenever you'd like to talk."

The file name must match the voice id exactly (case-sensitive).
