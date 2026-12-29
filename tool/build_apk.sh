#!/bin/bash
# Builds out/lantern-android-<abi>.apk in Docker.
#   IMAGE  an image with Flutter in /opt/flutter and the Android SDK
#   ABIS   which processors (default arm64-v8a armeabi-v7a)
# keystore/debug.keystore signs every build. Android refuses an update signed
# with another key: keep that folder and back it up.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
W=$(cd "$ROOT" && (pwd -W 2>/dev/null || pwd))
mkdir -p "$ROOT/out" "$ROOT/keystore"
MSYS_NO_PATHCONV=1 docker run --rm -i -e ABIS="${ABIS:-arm64-v8a armeabi-v7a}" \
  -v "$W:/src:ro" -v "$W/out:/out" -v "$W/keystore:/keystore" -v lantern-gradle:/gradle \
  "${IMAGE:-beamdisc-android-build}" bash -s <<'IN'
set -euo pipefail
app=/home/builder/app; mkdir -p $app /home/builder/.android; chown builder /gradle
tar -C /src --exclude=./build --exclude=./.dart_tool --exclude=./out --exclude=./keystore --exclude=./android/.gradle --exclude=./android/local.properties -cf - . | tar -C $app -xf -
sed -i 's/^org.gradle.jvmargs=.*/org.gradle.jvmargs=-Xmx2g -XX:MaxMetaspaceSize=768m/' $app/android/gradle.properties
[ -s /keystore/debug.keystore ] || keytool -genkeypair -keystore /keystore/debug.keystore -storetype PKCS12 -storepass android -keypass android -alias androiddebugkey -keyalg RSA -keysize 4096 -validity 10950 -dname CN=Lantern
cp /keystore/debug.keystore /home/builder/.android/; chown -R builder $app /home/builder/.android
platforms=""
for a in $ABIS; do case $a in arm64-v8a) p=android-arm64;; armeabi-v7a) p=android-arm;; x86_64) p=android-x64;; *) echo "unknown $a"; exit 1;; esac; platforms+=${platforms:+,}$p; done
su builder -c "export PATH=/opt/flutter/bin:\$PATH ANDROID_HOME=$ANDROID_HOME JAVA_HOME=$JAVA_HOME GRADLE_USER_HOME=/gradle; cd $app && flutter pub get >/dev/null && flutter build apk --release --split-per-abi --target-platform $platforms -P force-version-code-ignoring-abi=true"
for a in $ABIS; do cp $app/build/app/outputs/flutter-apk/app-$a-release.apk /out/lantern-android-$a.apk; done
ls -l /out
IN
