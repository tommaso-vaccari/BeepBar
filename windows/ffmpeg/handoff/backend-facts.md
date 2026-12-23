# #491 isolated voice on Windows: backend facts (2026-12-23)

## What the Mac does
ffmpeg decodes to 48 kHz mono WAV -> Apple voice isolation -> VoiceLeveler (pure Swift, Core) -> ffmpeg encodes.
Both kinds use the isolator: `.isolated` plays the isolated voice; `.levelled` detects the gain on it and applies it to the
original. So ADR 8.7 "levelled = ffmpeg only" no longer holds: parity needs an isolator for both. Without one the Mac falls
back to `filterChain`, which is what Windows has today with ffmpeg alone.

## Candidates
Sizes are uncompressed. DLL sizes: onnxruntime (ORT) and sherpa-onnx-core 2.0.4 wheels; DLLs = ORT + sherpa c-api + cxx-api.
x64 DLLs 17.8 + 5.9 + 0.8 MB; arm64 17.6 + 6.0 + 0.9 MB. Model files are the same on both.

| Backend | Code licence | Weights licence | x64 / arm64 | CPU cost (published, not measured by us) | Against Apple's isolation |
|---|---|---|---|---|---|
| ffmpeg `arnndn` + RNNoise model | LGPL (FFmpeg filter), BSD-3 (RNNoise) | none stated; GregorR says the models are not copyrightable [1], xiph's are unlicensed in the tarball [2] | +0.3 MB / +0.3 MB | very small net, no figure | weakest: old small model, noise only |
| DPDFNet2 48 kHz HR, sherpa-onnx | Apache-2.0 [3] | Apache-2.0 [4] | 35 MB / 35 MB | 2.42 GMAC/s [5], no RTF published | full band; quality unknown on lectures |
| DeepFilterNet3 | MIT or Apache-2.0 | not confirmed by the authors, question open [6] | not measured | RTF 0.19, one thread, i5-8250U [7]: ~6 s per 30 s segment | full band; quality unknown on lectures |
| GTCRN, sherpa-onnx | MIT [8] | MIT repo [8] | 25 MB / 25 MB | 33 MMAC/s, RTF 0.07, i5-12400 [8] | 16 kHz: nothing above 8 kHz, unfit for `.isolated` |

No Windows API that isolates voice from a file was found: Voice Focus / Voice Clarity act on microphone capture.
Size of the Apple path on the Mac: 0 bytes (part of macOS).

## What only Lorenzo's listening test can settle
- Whether words survive (the Mac has `.levelled` exactly for lectures where isolation eats them).
- Room echo and hum: Apple's unit removes much of both; none of these figures says whether a candidate does.
- Whether the keypoint leveler, tuned on Apple's output, behaves on another isolator's output.
CPU and peak memory on a real Windows laptop also remain to be measured.

## Recommendation
DPDFNet2 48 kHz through ONNX Runtime, in a helper process like ffmpeg: full band, the only neural candidate here with an
explicit licence on 48 kHz weights, ~35 MB of the 150 MB MSI budget. Commit to it only after CPU (per 30 s segment) and
listening are checked on Windows. If CPU fails, GTCRN can serve `.levelled` as detector only; `.isolated` still needs 48 kHz.

[1] https://github.com/GregorR/rnnoise-models  [2] https://github.com/xiph/rnnoise/issues/284
[3] https://github.com/ceva-ip/DPDFNet  [4] https://huggingface.co/Ceva-IP/DPDFNet
[5] https://k2-fsa.github.io/sherpa/onnx/speech-enhancement/dpdfnet.html  [6] https://github.com/Rikorose/DeepFilterNet/issues/717
[7] https://arxiv.org/pdf/2305.08227.pdf  [8] https://github.com/Xiaobin-Rong/gtcrn
