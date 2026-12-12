"""Rebuild the optional Android 12+ Camera2 overlay with JDK 21. No Android SDK required."""
import argparse
import hashlib
from pathlib import Path
import subprocess
import tarfile
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parent.parent
CACHE = ROOT / ".cache/controls"
DESTINATION = ROOT / "assets/camera-controls.jar"
PACKAGE = "com/genymobile/scrcpy"
VERSION = "5.0.1"


def fetch(name, url, digest):
    path = CACHE / name
    if not path.exists():
        subprocess.run(["curl", "-fLsS", "--proto", "=https", url, "-o", path], check=True)
    if hashlib.sha256(path.read_bytes()).hexdigest() != digest:
        raise ValueError(f"Unexpected digest for {path}")
    return path


def insert(path, marker, code):
    original = path.read_text()
    if marker not in original:
        raise ValueError(f"Unexpected scrcpy source in {path}")
    path.write_text("// Modified by DroidDozeCam to support Camera2 controls.\n" +
                    original.replace(marker, code + "\n" + marker, 1))


def build(stage):
    CACHE.mkdir(parents=True, exist_ok=True)
    source = fetch("scrcpy.tar.gz", f"https://codeload.github.com/Genymobile/scrcpy/tar.gz/refs/tags/v{VERSION}",
                   "a24b996ac23d0f674d3237c00b39a97829d8acbe9e1657a6c216fd51ea488ee5")
    platform = fetch("android.jar", "https://repo.maven.apache.org/maven2/org/robolectric/android-all/"
                     "16-robolectric-13921718-2/android-all-16-robolectric-13921718-2.jar",
                     "ead18e465e8a4c2b93a59d7d7a68c1830f3cd8f1b6bcdfd96f45d658ba979ce3")
    d8 = fetch("r8.jar", "https://dl.google.com/dl/android/maven2/com/android/tools/r8/8.9.35/r8-8.9.35.jar",
               "204b2fc2b0f4e888dc0ef748b58090def1bf4185068d36abbb94841dbc7107a8")
    src = stage / "src"
    prefix = f"scrcpy-{VERSION}/server/src/main/java/"
    with tarfile.open(source) as archive:
        for member in archive:
            if member.isfile() and member.name.startswith(prefix) and member.name.endswith(".java"):
                path = src / member.name[len(prefix):]
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(archive.extractfile(member).read())
    package = src / PACKAGE
    (package / "BuildConfig.java").write_text(f'package com.genymobile.scrcpy; public final class BuildConfig {{'
        f'public static final boolean DEBUG=false; public static final String VERSION_NAME="{VERSION}"; }}')
    camera = package / "video/CameraCapture.java"
    listing = package / "util/LogUtils.java"
    insert(camera, "                    CaptureRequest request = requestBuilder.build();",
           "                    if (!highSpeed) com.hedworth.droiddozecam.CameraControls.apply(requestBuilder, cameraManager.getCameraCharacteristics(cameraId));")
    insert(listing, "                    builder.append(')');\n\n                    if (includeSizes)",
           "                    com.hedworth.droiddozecam.CameraControls.describe(builder, characteristics);")
    classes = stage / "classes"
    classes.mkdir()
    subprocess.run(["javac", "-proc:none", "-implicit:none", "--release", "8", "-Xlint:-options", "-encoding", "UTF-8",
                    "-cp", platform, "-sourcepath", src, "-d", classes,
                    ROOT / "android/CameraControls.java", camera, listing], check=True)
    # Only these three classes and their inner classes go into the overlay.
    subprocess.run(["java", "-cp", d8, "com.android.tools.r8.D8", "--release", "--min-api", "31",
                    "--lib", platform, "--output", stage, *sorted(classes.rglob("*.class"))], check=True)
    with zipfile.ZipFile(stage / "controls.jar", "w") as jar:
        jar.writestr(zipfile.ZipInfo("classes.dex"), (stage / "classes.dex").read_bytes())
    return (stage / "controls.jar").read_bytes()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as temp:
        data = build(Path(temp))
        print(hashlib.sha256(data).hexdigest())
        if args.check:
            if DESTINATION.read_bytes() != data:
                raise SystemExit("Bundled Camera2 helper differs from the source build")
        else:
            DESTINATION.write_bytes(data)
