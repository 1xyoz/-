#!/usr/bin/env bash
# Builds libcrhelper.so (arm64-v8a) and crhelper.dex. Also runs in GitHub Actions (.github/workflows/clashhog.yml).
#   ANDROID_NDK   path to an NDK (r26+)
#   ANDROID_SDK   path to the SDK (uses the newest platforms/android-* and build-tools with d8)
set -euo pipefail
cd "$(dirname "$0")"
: "${ANDROID_NDK:?set ANDROID_NDK}"
: "${ANDROID_SDK:?set ANDROID_SDK}"
BT=$(ls -d "$ANDROID_SDK"/build-tools/* | sort -V | tail -1)
PLATFORM=$(ls -d "$ANDROID_SDK"/platforms/android-* | sort -V | tail -1)
JAR="$PLATFORM/android.jar"
[ -f "$JAR" ] || { echo "android.jar not found under $ANDROID_SDK/platforms"; exit 1; }

cmake -S . -B build-android -G Ninja \
  -DCMAKE_TOOLCHAIN_FILE="$ANDROID_NDK/build/cmake/android.toolchain.cmake" \
  -DANDROID_ABI=arm64-v8a -DANDROID_PLATFORM=android-26 -DCMAKE_BUILD_TYPE=Release
cmake --build build-android

mkdir -p build-java/classes build-java/dex
javac --release 8 -cp "$JAR" -d build-java/classes java/com/crhelper/Overlay.java
"$BT/d8" --release --min-api 26 --lib "$JAR" --output build-java/dex $(find build-java/classes -name '*.class')
cp build-java/dex/classes.dex build-java/crhelper.dex

echo "so : build-android/libcrhelper.so"
echo "dex: build-java/crhelper.dex"
echo "next: PATH=\"$BT:\$PATH\" python3 patch/patch_apk.py base.apk --so build-android/libcrhelper.so --dex build-java/crhelper.dex [--split split_config.arm64_v8a.apk ...]"
