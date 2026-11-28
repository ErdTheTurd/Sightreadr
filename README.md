# Sightread

An open-source iPhone app that turns a photo of printed sheet music into playback.

**v0:** Bundled sample scores play with tempo, instrument, transpose, and follow-along highlighting. Photo capture and import work; reading notes from photos comes next.

## Requirements

- Xcode 27.2
- iOS 27.1+

## Build

Open `Sightreadr.xcodeproj` in Xcode and run the Sightreadr scheme.

## License

Sightread is licensed under the GNU Affero General Public License v3.0 (AGPL-3.0). See [LICENSE](LICENSE).

## Third-party assets

- **Bravura** font by Steinberg — SIL Open Font License 1.1
- **GeneralUser GS** SoundFont by S. Christian Collins — GeneralUser GS License v2.0
- **Upright Piano KW** SoundFont by FreePats (Gonzalo and Roberto) — CC0 1.0 (used for Piano)
- **Clarinet** SoundFont by FreePats (Tyler Dence, Kaili Dence, Roberto) — CC0 1.0 (used for Clarinet)
- **homr** by Christian Liebhardt (https://github.com/liebharc/homr, AGPL-3.0) — the Staff2Score models (version 509) are downloaded on first use from this repo’s release `omr-models-v1`, and the staff-reading pipeline in `Sightreadr/OMR` is a Swift port of homr’s approach
- **ONNX Runtime** 1.30.0 by Microsoft (MIT), obtained from the official NuGet package

See [Sightreadr/Resources/Licenses/ThirdPartyNotices.md](Sightreadr/Resources/Licenses/ThirdPartyNotices.md) for full notices.

## ONNX Runtime (native)

Fetch the iOS xcframework before building for device/simulator (binaries are not committed):

```bash
./Scripts/fetch-onnxruntime.sh
```

