#!/bin/zsh
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
SDK="$HOME/Library/Android/sdk"
BT="$SDK/build-tools/36.0.0"
PLATFORM="$SDK/platforms/android-36/android.jar"
JAVA_HOME="/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home"
export PATH="$JAVA_HOME/bin:$PATH"

BUILD="$DIR/build"
rm -rf "$BUILD"
mkdir -p "$BUILD/gen" "$BUILD/obj" "$BUILD/res_flat" "$BUILD/dex"

# 1. Compile resources
"$BT/aapt2" compile --dir "$DIR/res" -o "$BUILD/res_flat/"
"$BT/aapt2" link \
  -o "$BUILD/unaligned.apk" \
  -I "$PLATFORM" \
  --manifest "$DIR/AndroidManifest.xml" \
  --java "$BUILD/gen" \
  "$BUILD/res_flat/"*.flat

# 2. Compile Java sources
find "$DIR/src" "$BUILD/gen" -name "*.java" > "$BUILD/sources.txt"
javac --release 11 -cp "$PLATFORM" -d "$BUILD/obj" @"$BUILD/sources.txt"

# 3. Convert class files to DEX
"$BT/d8" --lib "$PLATFORM" --min-api 26 --output "$BUILD/dex" $(find "$BUILD/obj" -name "*.class")

# 4. Package classes.dex into APK
(cd "$BUILD/dex" && zip -q "$BUILD/unaligned.apk" classes.dex)

# 5. Zipalign
"$BT/zipalign" -f 4 "$BUILD/unaligned.apk" "$BUILD/aligned.apk"

# 6. Sign with persistent keystore
KS="$HOME/.local/share/win-mac-clipsync/winmachub_android.keystore"
if [ ! -f "$KS" ]; then
  keytool -genkeypair -v -keystore "$KS" -alias winmachub \
    -keyalg RSA -keysize 2048 -validity 10000 \
    -storepass "${WINMACHUB_KS_PASS:-changeit_local_only}" -keypass "${WINMACHUB_KS_PASS:-changeit_local_only}" \
    -dname "CN=WinMacHub, OU=Local, O=WinMacHub, L=Local, ST=Local, C=CN" >/dev/null 2>&1
fi

"$BT/apksigner" sign \
  --ks "$KS" \
  --ks-key-alias winmachub \
  --ks-pass pass:${WINMACHUB_KS_PASS:-changeit_local_only} \
  --key-pass pass:${WINMACHUB_KS_PASS:-changeit_local_only} \
  --out "$BUILD/WinMacHub.apk" \
  "$BUILD/aligned.apk"

"$BT/apksigner" verify --print-certs "$BUILD/WinMacHub.apk"
cp "$BUILD/WinMacHub.apk" "$HOME/.local/share/win-mac-clipsync/server/Resources/WinMacHub.apk"
cp "$BUILD/WinMacHub.apk" "$HOME/.local/share/win-mac-files/WinMacHub.apk"
ls -lh "$BUILD/WinMacHub.apk"
echo "APK_BUILD_OK"
