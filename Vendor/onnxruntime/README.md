# ONNX Runtime (iOS)

This directory holds the ONNX Runtime **1.30.0** CPU `onnxruntime.xcframework` used by Sightreadr’s on-device OMR pipeline.

## Why NuGet?

The official ONNX Runtime GitHub release assets have returned **404** since 17 Nov 2026, and `download.onnxruntime.ai` presents a mismatched TLS certificate. The binaries are therefore obtained from the official NuGet package:

[`Microsoft.ML.OnnxRuntime` 1.30.0](https://www.nuget.org/packages/Microsoft.ML.OnnxRuntime/1.30.0)

## Fetch

Binaries are **not** committed. From the repo root:

```bash
./Scripts/fetch-onnxruntime.sh
```

The script is idempotent: if `onnxruntime.xcframework/Info.plist` already exists, it exits successfully without re-downloading.
