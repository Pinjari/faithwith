# Live call voice previews (authentic samples only)

The Profile voice picker plays one short, fixed line in each Live call voice.
Previews must be **recorded from the actual Gemini Live prebuilt voice** (the
same voice id the Worker applies). Do not substitute device text-to-speech or
another synthesizer: the picker would then claim a voice it is not playing.

Until a file is present, that voice's Play button shows "Preview not available
yet" and nothing plays. The microphone and Live Call are never started for a
preview.

The six WAV files were generated locally from the named Gemini Live voices using the fixed line below.

## Files

| Voice id (`lib/core/live_call/live_call_voice.dart`) | Asset path |
| --- | --- |
| Sulafat (Warm, default) | `assets/voices/Sulafat.wav` |
| Achernar (Soft) | `assets/voices/Achernar.wav` |
| Vindemiatrix (Gentle) | `assets/voices/Vindemiatrix.wav` |
| Callirrhoe (Easy-going) | `assets/voices/Callirrhoe.wav` |
| Aoede (Breezy) | `assets/voices/Aoede.wav` |
| Charon (Informative) | `assets/voices/Charon.wav` |

Format: WAV (PCM16), 24 kHz, mono, 3–5 seconds, peak normalized to about
-3 dBFS, no music or effects. Gemini Live audio output is already 24 kHz mono
PCM16, so a captured reply can be wrapped in a WAV header unchanged.

Line (identical for every voice):

> "Peace be with you. I'm here whenever you'd like to talk."

The file name must match the voice id exactly (case-sensitive).
