# Camera2 controls

The bundled `camera-controls.jar` adds Camera2 capability discovery and lens settings to the pinned scrcpy 5.0.1 server. The original server stays unchanged. The app checks both SHA-256 digests before copying the files over USB.

For capability discovery, the app puts the helper first on the Android classpath. Its modified `LogUtils` adds exposure compensation steps, maximum manual focus distance and supported white balance presets to each camera listing. If the command fails, the app retries with the standard server.

During capture the helper is only loaded for manual lens settings up to 60 fps. Its modified `CameraCapture` applies the requested values to the recording request builder. The values travel as numeric environment variables. The helper checks them against the selected camera at startup. Focus uses Camera2 lens units, which can be approximate on uncalibrated lenses. Zoom and torch still use the standard control channel.

The standard scrcpy cleanup subprocess only loads the first classpath entry. During manual lens capture the host handles cleanup of both temporary jars, including on startup errors. An interrupted USB connection can leave temporary files on the phone.

## Rebuild

Normal app builds use the checked-in helper. To verify it, use JDK 21 and Python 3 from the repository root.

```sh
python3 android/build-controls.py --check
```

The script downloads SHA-256 pinned scrcpy sources, Robolectric Android API classes and D8 into `.cache/controls`. It compiles only the helper and the two modified classes plus their nested classes. To regenerate the jar after changing the source, omit `--check`, review the changes and update the digest in both `Configuration.swift` and `scripts/make-bundles.py`. Run the full suite and verify the selected lens on a real phone before release.

See [third-party notices](../THIRD-PARTY-NOTICES.md) and [scrcpy's license](LICENSE-scrcpy.txt).
