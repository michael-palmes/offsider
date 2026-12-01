# Install

```bash
brew install michael-palmes/tap/offsider
```

You need:

- An Apple silicon Mac (arm64) on macOS 26 or later. Intel Macs are not supported.
- Xcode 26 or later, selected with `xcode-select`, `offsider xcode use` or `DEVELOPER_DIR`, even if you only drive Android, because the binary links the simulator frameworks. Tested on Xcode 27, where simulators run under Device Hub and Simulator.app is not required.
- For Android: the Android SDK with Platform-Tools (and the Android Emulator for emulators) and `arm64-v8a` system images, tested on API 36 (the adb fallback needs API 33 or later); screen reads, selectors and taps are also checked on Android 9, API 28. Offsider finds the SDK through `ANDROID_HOME`, `ANDROID_SDK_ROOT`, `~/Library/Android/sdk` (where Android Studio installs it) or `adb` on your `PATH`.
- For a physical iPhone or iPad: a USB cable. The host's Xcode decides which commands work; see [Physical iPhones and iPads](ios-devices.md).

To install the signed release tarball by hand instead, see [Verified tarball](#verified-tarball). To build from source, run `make setup` in a clone ([Building from source](building.md)).

## Verified tarball

Each release publishes `offsider-<version>-arm64.tar.gz`, a `SHA256SUMS` file and a GitHub build provenance attestation from `.github/workflows/release.yml`, whose build job holds no secrets: a separate job signs and notarises the payload it built ([Release integrity](../SECURITY.md#release-integrity)). From 0.18.0 it also attaches the provenance bundle (`offsider-<version>-arm64.tar.gz.intoto.jsonl`), the SBOM (`offsider-<version>.cdx.json`), `SECURITY.md` as of that version and `build-info.txt` (runner, Xcode, Swift, the idb pin, the helper's digest and the commit), each listed in `SHA256SUMS` and attested. The binary is signed with a Developer ID certificate, runs with library validation on (it loads only frameworks signed by the same team or by Apple) and is notarised. `--signer-workflow` and `--source-ref` check that the attestation came from the release workflow building that tag.

```bash
VERSION=$(gh release view --repo michael-palmes/offsider --json tagName -q .tagName | sed 's/^v//')   # the latest release
gh release download "v${VERSION}" --repo michael-palmes/offsider \
  --pattern "offsider-${VERSION}-arm64.tar.gz" --pattern SHA256SUMS
shasum -a 256 -c SHA256SUMS --ignore-missing
gh attestation verify "offsider-${VERSION}-arm64.tar.gz" --repo michael-palmes/offsider \
  --signer-workflow michael-palmes/offsider/.github/workflows/release.yml --source-ref "refs/tags/v${VERSION}" \
  --deny-self-hosted-runners
mkdir -p ~/.local/offsider && tar -xzf "offsider-${VERSION}-arm64.tar.gz" -C ~/.local/offsider
codesign -dv --verbose=4 ~/.local/offsider/offsider
```

To verify without asking GitHub for the attestation, download the bundle too and check the tarball against it:

```bash
gh release download "v${VERSION}" --repo michael-palmes/offsider --pattern "offsider-${VERSION}-arm64.tar.gz.intoto.jsonl"
gh attestation verify "offsider-${VERSION}-arm64.tar.gz" --bundle "offsider-${VERSION}-arm64.tar.gz.intoto.jsonl" \
  --repo michael-palmes/offsider --signer-workflow michael-palmes/offsider/.github/workflows/release.yml \
  --source-ref "refs/tags/v${VERSION}" --deny-self-hosted-runners
```

Add `--custom-trusted-root` with a file from `gh attestation trusted-root` to verify with no network at all. The SBOM is CycloneDX 1.6: the Swift packages, the idb fork with its upstream, the bundled frameworks, the Android helper, and the Xcode and macOS frameworks loaded at run time and never shipped. It is attested on the tarball; check it with the first `gh attestation verify` above plus `--predicate-type https://cyclonedx.org/bom`.

[Verify an install](../SECURITY.md#verify-an-install) also checks the signing team and the entitlements.

Keep the `offsider` binary beside its `Frameworks/` directory and resource bundle, then put a symlink on your `PATH` rather than moving the binary:

```bash
mkdir -p ~/.local/bin
ln -s ~/.local/offsider/offsider ~/.local/bin/offsider   # ~/.local/bin must be on your PATH
offsider --version
```
