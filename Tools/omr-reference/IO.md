# homr Staff2Score ONNX I/O (version 509), verified with onnxruntime on the box

Encoder: input "input" float32 [1,1,256,1280]; output "output" float32 [1,1280,512].
Canvas: grayscale staff crop, resized to fit 256x1280 keeping aspect ratio, left-aligned, vertically centred, white (255) padding.
Normalize: v = ((p/255) - 0.7931) / 0.1738.

Decoder inputs (39): rhythms, pitchs, lifts, articulations, slurs: int64 [1,1] (last predicted token of each stream; step 0 uses BOS=1 for all);
context float32 [1, N, 512]: step 0 = full encoder output (N=1280); steps > 0 = context[:, :0, :] i.e. N=0 (empty tensor);
cache_len int64 [1] = step; cache_in0..cache_in31 float32 [1,8,step,64] (step 0: zero-length dim).
Decoder outputs (39): out_rhythms [1,1,278], out_pitchs [1,1,72], out_lifts [1,1,7], out_positions [1,1,5], out_articulations [1,1,89], out_slurs [1,1,5], attention [2], cache_out0..31 [1,8,step+1,64] -> feed as next cache_in.
Greedy argmax of each logits stream; stop when rhythm == EOS (2) or after max_seq_len (608) steps. Map indices via homr-vocab.json (index -> token string).
Symbol = {rhythm, pitch, lift, position}. Drop symbols whose position is "lower" when reading a single staff; for grand staff keep both (upper = treble staff, lower = bass staff).

Reference implementation: lite2.py (page -> staves -> systems -> canvases -> symbols), tokens2events.py (symbols -> note events with key signature, accidentals, chords).
Golden outputs: golden/*.json are lite2.py output for images/*. Expected accuracy on images/: 100% pitch+rhythm for all six (box reference).

# ONNX Runtime for iOS (GitHub repos for ONNX Runtime are 404 since 17 Nov 2026; download.onnxruntime.ai has a broken TLS cert)
Source: NuGet package Microsoft.ML.OnnxRuntime 1.30.0 (published 2026-09-10 on nuget.org, before the incident).
URL: https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime/1.30.0/microsoft.ml.onnxruntime.1.30.0.nupkg (157,230,753 bytes)
nupkg sha256: 30df119bd9164eaa187666d93147448fdd4a9a1a3caf83f1505daf7af2d1c5d2
Inside: runtimes/ios/native/onnxruntime.xcframework.zip sha256 eb5939cdf6f3d406e694b35accd1e0298b452966c15d6ab5f0e671b9b29398a9
xcframework slices: ios-arm64, ios-arm64_x86_64-simulator, ios-arm64_x86_64-maccatalyst; each onnxruntime.framework is a STATIC archive with Headers/onnxruntime_c_api.h (C API). Needs -lc++ and CoreML (weak), Foundation.
