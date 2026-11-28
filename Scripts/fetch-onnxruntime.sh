#!/usr/bin/env bash
# Download ONNX Runtime 1.30.0 (CPU) iOS xcframework from NuGet into Vendor/onnxruntime/.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="${ROOT}/Vendor/onnxruntime"
MARKER="${DEST}/onnxruntime.xcframework/Info.plist"

if [[ -f "${MARKER}" ]]; then
  echo "ONNX Runtime already present at ${DEST}/onnxruntime.xcframework — skipping."
  exit 0
fi

NUPKG_URL="https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime/1.30.0/microsoft.ml.onnxruntime.1.30.0.nupkg"
NUPKG_SHA="30df119bd9164eaa187666d93147448fdd4a9a1a3caf83f1505daf7af2d1c5d2"
ZIP_SHA="eb5939cdf6f3d406e694b35accd1e0298b452966c15d6ab5f0e671b9b29398a9"
ZIP_INNER="runtimes/ios/native/onnxruntime.xcframework.zip"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/onnxruntime-fetch.XXXXXX")"
cleanup() { rm -rf "${TMP}"; }
trap cleanup EXIT

NUPKG="${TMP}/microsoft.ml.onnxruntime.1.30.0.nupkg"
echo "Downloading ${NUPKG_URL} ..."
curl -fL --retry 3 -C - -o "${NUPKG}" "${NUPKG_URL}"

GOT_NUPKG="$(shasum -a 256 "${NUPKG}" | awk '{print $1}')"
if [[ "${GOT_NUPKG}" != "${NUPKG_SHA}" ]]; then
  echo "ERROR: nupkg sha256 mismatch" >&2
  echo "  expected: ${NUPKG_SHA}" >&2
  echo "  got:      ${GOT_NUPKG}" >&2
  exit 1
fi

EXTRACT="${TMP}/extracted"
mkdir -p "${EXTRACT}"
# nupkg is a zip
unzip -q -o "${NUPKG}" "${ZIP_INNER}" -d "${EXTRACT}"
unzip -q -o "${NUPKG}" "LICENSE" "ThirdPartyNotices.txt" -d "${EXTRACT}" || true

ZIP_PATH="${EXTRACT}/${ZIP_INNER}"
if [[ ! -f "${ZIP_PATH}" ]]; then
  echo "ERROR: ${ZIP_INNER} not found inside nupkg" >&2
  exit 1
fi

GOT_ZIP="$(shasum -a 256 "${ZIP_PATH}" | awk '{print $1}')"
if [[ "${GOT_ZIP}" != "${ZIP_SHA}" ]]; then
  echo "ERROR: onnxruntime.xcframework.zip sha256 mismatch" >&2
  echo "  expected: ${ZIP_SHA}" >&2
  echo "  got:      ${GOT_ZIP}" >&2
  exit 1
fi

mkdir -p "${DEST}"
unzip -q -o "${ZIP_PATH}" -d "${DEST}"

if [[ -f "${EXTRACT}/LICENSE" ]]; then
  cp "${EXTRACT}/LICENSE" "${DEST}/LICENSE"
fi
if [[ -f "${EXTRACT}/ThirdPartyNotices.txt" ]]; then
  cp "${EXTRACT}/ThirdPartyNotices.txt" "${DEST}/ThirdPartyNotices.txt"
fi

if [[ ! -f "${MARKER}" ]]; then
  echo "ERROR: expected ${MARKER} after unzip" >&2
  exit 1
fi

echo "ONNX Runtime installed at ${DEST}/onnxruntime.xcframework"
