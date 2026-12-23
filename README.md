<h1 align="center">
  <a href="https://droiddozecam.bigsy.uk/"><img src="docs/images/droiddozecam.webp" width="960" alt="DroidDozeCam — Screen off. Camera on. A locked Android phone connected over USB to a Mac on a simulated video call."></a>
</h1>

**Use your Android phone as a Mac webcam, even when it’s locked and the screen is off.** DroidDozeCam runs in the Mac menu bar and sends video over USB. No Android app or root access required.

**[Download for Mac](https://github.com/Bigsy/droid-doze-cam/releases/latest/download/DroidDozeCam-macos-arm64.dmg)** · [Try the interactive demo](https://droiddozecam.bigsy.uk/#demo) · [Release notes](https://github.com/Bigsy/droid-doze-cam/releases/latest) · [Troubleshooting](#troubleshooting)

<p align="center">
  <img src="docs/images/preview.webp" width="480" alt="DroidDozeCam Settings with the preview open above the framing and background controls. The preview shows a simulated call.">
</p>

## What you need

- **Mac with Apple silicon** running macOS 13 or later. The signed, notarized download is a developer preview. Intel Macs are unverified.
- **Android 12 or later** and a USB **data** cable. A charging-only cable won’t work.
- **A microphone** for calls. Use your Mac’s mic or a headset. DroidDozeCam supplies video only.

Screen-off capture was tested on a **Samsung Galaxy S23 Ultra** with Photo Booth and Google Meet in Chrome on earlier builds. Other phones and firmware may behave differently. [See device and release checks](docs/VERIFICATION.md).

## Set up your first call

### 1. Install on your Mac

1. Open the [DMG](https://github.com/Bigsy/droid-doze-cam/releases/latest/download/DroidDozeCam-macos-arm64.dmg), drag **DroidDozeCam** into **Applications** and launch it from there.
2. In **Settings → Setup**, click **Download ADB…** and accept Google’s terms. If Android Debug Bridge is already installed on your Mac, click **Choose Existing…**.

### 2. Connect and authorize your phone

1. On the phone, open **Settings → About phone**. On Samsung, open **Software information** as well.
2. Tap **Build number** seven times. Enter your PIN if prompted.
3. Return to Settings, find **Developer options** (sometimes under **System**) and turn on **USB debugging**.
4. Connect the USB cable, unlock the phone and approve **Allow USB debugging?** for your Mac.

> [!IMPORTANT]
> USB debugging grants access beyond the camera. Only approve a Mac you trust. On your own Mac, select **Always allow from this computer** to skip the prompt on future connections.

Can’t find the switch? See Google’s [Developer options](https://developer.android.com/studio/debug/dev-options) and [ADB authorization](https://developer.android.com/tools/adb#Enabling) guides.

### 3. Enable the webcam

Back in **Settings → Setup**, check that **App**, **ADB** and **Phone** have green ticks. Choose **Set Up Camera…** and approve the camera extension when macOS asks.

<p align="center">
  <img src="docs/images/setup.png" width="556" alt="Setup example with the Mac app installed, ADB available and phone authorized. Set Up Camera starts the service and enables the webcam.">
</p>

When Setup says **Ready for calls**, select **DroidDozeCam** in your video app’s camera menu. Position the phone, lock it and check that the picture continues.

**Next time**, plug in the locked phone and open your video app. Capture starts when an app requests video and stops when the last stream closes. **Show preview** in Settings also starts capture. Turn it off or close Settings when you’re done framing the shot.

## During a call

Click **DroidDozeCam in the menu bar** to switch cameras, adjust zoom, turn on the torch, mirror the picture or blur the background. Your Mac processes video locally. DroidDozeCam doesn’t record or upload it. Your call app controls what it shares.

<p align="center">
  <img src="docs/images/menu.png" width="300" alt="DroidDozeCam menu with sample streaming statistics and the pause, mirror, background blur, torch, zoom and camera controls.">
</p>

**Pause Camera** stops on-demand capture and sends black frames to any open call or preview. The pause survives an app quit or Mac restart. **Resume Camera** lets a waiting app start the camera immediately. Quitting the menu bar app alone leaves the camera service running.

<details>
<summary><strong>Read the streaming statistics</strong></summary>

The menu shows input and output frame rates, dropped frames, source resolution, requested phone rate and decoder type. Rates refresh every two seconds. Output includes repeated frames and black frames sent by the extension. An older extension may show a dash until you update it.

**Fallback** means the phone connected but didn’t initially send a picture. The service retried at a lower frame rate or smaller source size. Your saved settings and Mac output size stay the same.

</details>

### Camera and image settings

The default output is **1080p at up to 60 fps**. When the receiving app uses 30 fps or less, DroidDozeCam requests 30 fps from the phone. Actual rates depend on the phone, USB connection and receiving app.

<details>
<summary><strong>Capture</strong> · Camera selection, resolution, frame rate, zoom and torch</summary>

<p align="center">
  <img src="docs/images/capture.png" width="556" alt="Capture settings showing 1080p, 60 fps, 20 Mbps, automatic back camera, automatic source size and encoder, and 1× zoom.">
</p>

- **Output size** sets the largest picture Mac apps receive. **Source size** sets what the phone captures. Leave source size and **H.264 encoder** on Automatic unless you need a specific mode.
- **Camera zoom** happens on the phone before encoding. Drag the slider or enter a ratio to one decimal place. The phone decides whether to switch lenses or zoom digitally. Live zoom changes in roughly 6% steps, so it can be about 3% off until capture restarts.
- **Torch** turns on the light if the selected camera supports it. Torch and zoom changes apply live, with zoom taking effect when you release the slider. Other capture changes briefly restart the picture.

DroidDozeCam remembers the camera, source size, zoom, torch and encoder for each phone. Switching cameras resets the source size, zoom and torch. Reported modes may not all work, and you can try frame rates the phone doesn’t list.

</details>

<details>
<summary><strong>Lens</strong> · Exposure, focus and white balance</summary>

On supported cameras, adjust exposure compensation, manual focus and white balance presets. Higher focus values bring the focus closer. Choose **Use Automatic Controls** to reset.

Lens changes briefly restart capture. The app remembers them per phone and resets them when you switch cameras. Capture above 60 fps uses automatic lens settings.

</details>

<details>
<summary><strong>Image</strong> · Rotation, framing, mirroring and background blur</summary>

<p align="center">
  <img src="docs/images/image.png" width="556" alt="Image settings with Fill framing, Mac crop at 1× and the background blur strength slider enabled.">
</p>

Rotate or mirror the picture, choose Fit or Fill, or adjust background blur strength during a call. **Mac crop** enlarges the image after it reaches the Mac, independently of phone zoom.

**Show preview** displays the picture Mac apps receive. Some call apps mirror your own view. macOS may ask for camera access the first time you preview.

</details>

## Troubleshooting

| Symptom | What to try |
| --- | --- |
| Phone missing or unauthorized | Check the data cable and USB debugging. Reconnect, unlock the phone and approve this Mac again if prompted. |
| macOS is waiting for approval | Choose **Open Camera Extensions…**. Enable DroidDozeCam in **System Settings → General → Login Items & Extensions → Camera Extensions**. On older macOS versions, check **Privacy & Security**. |
| Camera missing from video apps | Check all five items in **Settings → Setup**. If it asks for a restart, macOS did not start the camera extension and only a restart brings it back. Use the signed release. An unsigned build can’t activate the extension. |
| Webcam ready but preview unavailable | Choose **Reopen App for Preview**, then turn on **Show preview** again. This refreshes the camera list without stopping the service. |
| Black picture | Check for **Resume Camera** in the menu bar. Check Android camera access and close other apps using the phone camera. |
| Still no picture | Try automatic source size and encoder, 30 fps, 1× phone zoom and torch off. Then choose **Settings → Setup → Restart Service**. |

<details>
<summary><strong>Use a different phone</strong></summary>

Connect it and run **Set Up Camera…** again. The service only uses phones you’ve set up. If several are connected, it prefers the one set up most recently. A call already in progress stays on its original phone.

</details>

<details>
<summary><strong>Update or uninstall DroidDozeCam</strong></summary>

Choose **Check for Updates…** in the menu bar or opt in to daily checks in **Settings → Updates**. [Sparkle](https://sparkle-project.org/documentation/) verifies signed updates from GitHub Releases. You choose when to install. Older versions without the updater need a manual install first.

Close previews and camera apps before updating. The app stops its login service for installation and restores it on relaunch. Settings and downloaded ADB are retained. Updating from 0.1.3 or earlier, the app asks before it replaces the camera extension, because you may have to restart your Mac to get the camera back. Choose **Later** to keep using the previous one. Follow any macOS approval or restart prompt.

To uninstall, choose **Settings → Setup → Remove Camera Setup…**. Once macOS has deactivated the extension, restart if requested and remove the app from Applications.

</details>

## How it works

The Mac uses ADB over USB to run a temporary, checksum-verified [scrcpy 5.0.1](https://github.com/Genymobile/scrcpy) camera helper on the phone. A [Camera2 helper](android/README.md) discovers lens capabilities and applies manual lens settings at up to 60 fps. Normal shutdown removes the temporary helpers.

The Mac decodes the video, applies image adjustments and delivers frames to video apps through a Core Media I/O camera extension. If the phone’s lock screen lights up during a call, the service turns it off when capture ends. It leaves an unlocked phone alone.

[Security and privacy](SECURITY.md) · [Architecture](docs/ARCHITECTURE.md) · [Platform support](docs/PLATFORMS.md)

## Building from source

You’ll need Xcode 15 or later with the macOS SDK, Swift 5.9 or later and Python 3. For a working system webcam, use the signed release or follow the [signing and activation guide](docs/DROIDDOZECAM_SIGNING.md).

<details>
<summary><strong>Build, test and install a development version</strong></summary>

```bash
git clone https://github.com/Bigsy/droid-doze-cam.git
cd droid-doze-cam
./scripts/build.sh --unsigned
./scripts/test.sh
```

The unsigned build supports preview and diagnostics. The test suite builds a separate unsigned app outside `dist/` and doesn’t activate a camera extension or validate a physical phone.

The build downloads verified copies of the pinned scrcpy server and its license into `.cache/` when needed. Install ADB separately through Setup or your existing Platform-Tools installation.

Run `./scripts/install.sh` or `make install` to install the existing `dist/DroidDozeCam.app` and CLI launcher. This can replace a signed copy in Applications with the development build. It doesn’t rebuild the app.

[Contributing and device reports](CONTRIBUTING.md) · [Release guide](docs/RELEASE.md) · [App update feed](docs/RELEASE.md#app-update-feed)

</details>

<details>
<summary><strong>Use the command line</strong></summary>

After installing the CLI launcher, stop the login service before running standalone capture commands. These commands run independently of **Pause Camera**.

```bash
droiddozecam devices
droiddozecam cameras
droiddozecam cameras --json
droiddozecam preview --source android --require-hardware
droiddozecam preview --source android --camera-zoom 2 --camera-torch
# Test pattern through the camera extension (requires a signed installation)
droiddozecam serve --source test
droiddozecam doctor --json
droiddozecam help
```

</details>

## Credits and license

DroidDozeCam is an Android-over-USB fork of [PhoneCam](https://github.com/wybaby168/phonecam). The source also includes native UVC, iPhone Continuity Camera and optional Syphon/OBS paths.

[MIT license](LICENSE) · [Third-party notices](THIRD-PARTY-NOTICES.md) · [Changelog](CHANGELOG.md) · [Report an issue](https://github.com/Bigsy/droid-doze-cam/issues)
