#!/bin/bash
# Verify all five local debug artifacts before replacing the current manifest.
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(awk '$1 == "version:" {print $2}' pubspec.yaml)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+\+[0-9]+$ ]] || exit 2
name=${version%+*}
number=${version#*+}
prefix="OpenM-$name"
android="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}/build-tools/${ANDROID_BUILD_TOOLS:-36.0.0}"
out=build/deliverables
mkdir -p "$out"
stage=$(mktemp -d "$PWD/build/package.XXXXXX")
echo "Verification directory: $stage"
mkdir -p "$stage"/{previous,new,mac,sim,ios}
apk="$stage/new/$prefix-android-arm64-debug.apk"
cp build/app/outputs/flutter-apk/app-debug.apk "$apk"
"$android/aapt" dump badging "$apk" > "$stage/badging"
grep -F "versionCode='$number' versionName='$name'" "$stage/badging"
grep -F "native-code: 'arm64-v8a'" "$stage/badging"
"$android/apksigner" verify --verbose "$apk" > "$stage/android-signature"
grep -F 'Verified using v2 scheme (APK Signature Scheme v2): true' "$stage/android-signature"
"$android/zipalign" -c -P 16 4 "$apk"
unzip -tq "$apk"
unzip -p "$apk" lib/arm64-v8a/libopenm_core.so > "$stage/core.so"
file "$stage/core.so" | grep 'aarch64'

pack() {
  local app="$1" target="$2" dest="$3" archive plist
  archive="$stage/new/$prefix-$target.zip"
  ditto -c -k --sequesterRsrc --keepParent "$app" "$archive"
  unzip -tq "$archive"
  ditto -x -k "$archive" "$stage/$dest"
  plist="$stage/$dest/$(basename "$app")"
  if [[ "$dest" == mac ]]; then plist="$plist/Contents"; fi
  [[ "$(plutil -extract CFBundleShortVersionString raw "$plist/Info.plist")" == "$name" ]]
  [[ "$(plutil -extract CFBundleVersion raw "$plist/Info.plist")" == "$number" ]]
}
pack build/macos/Build/Products/Debug/听澜.app macos-arm64-debug mac
pack build/ios/iphoneos/Runner.app ios-arm64-unsigned-debug ios
pack build/ios/Debug-iphonesimulator/Runner.app ios-simulator-arm64-debug sim
codesign --verify --deep --strict "$stage/mac/听澜.app"
codesign --verify --deep --strict "$stage/sim/Runner.app"
if codesign -d "$stage/ios/Runner.app" >/dev/null 2>&1; then echo 'unexpected device signature'; exit 1; fi
for target in sim ios; do
  expected=IOS
  if [[ "$target" == sim ]]; then expected=IOSSIMULATOR; fi
  app="$stage/$target/Runner.app"
  for file in "$app/Runner" "$app"/*.dylib "$app"/Frameworks/*.framework; do
    if [[ -d "$file" ]]; then file="$file/$(basename "$file" .framework)"; fi
    platform=$(xcrun vtool -arch arm64 -show-build "$file" | awk '$1=="platform"{print $2} $2=="LC_VERSION_MIN_IPHONEOS"{print "IOS"}')
    if [[ "$platform" != "$expected" ]]; then echo "$file targets $platform, expected $expected"; exit 1; fi
  done
  echo "$target SDKs correct"
done
for file in "$stage"/{sim,ios}/Runner.app/Frameworks/openm_core.framework/openm_core "$stage"/mac/听澜.app/Contents/Frameworks/openm_core.framework/openm_core; do
  for symbol in openm_call openm_free; do xcrun nm -arch arm64 -gU "$file" | grep -E " _$symbol$"; done
done

dmg="$stage/new/$prefix-macos-arm64-debug.dmg"
ln -s /Applications "$stage/mac/Applications"
hdiutil create -quiet -volname "听澜 $name" -srcfolder "$stage/mac" -format UDZO "$dmg"
hdiutil verify -quiet "$dmg"
for file in "$stage"/new/* "$out"/SHA256SUMS; do
  old="$out/$(basename "$file")"
  if [[ -f "$old" ]]; then cp -p "$old" "$stage/previous/"; fi
done
# Keep the manifest limited to this exact invocation, not older archives.
artifacts=()
for file in "$stage"/new/*; do
  cp "$file" "$out/"
  artifacts+=("$out/$(basename "$file")")
done
shasum -a 256 "${artifacts[@]}" > "$stage/SHA256SUMS"
shasum -a 256 -c "$stage/SHA256SUMS"
cp "$stage/SHA256SUMS" "$out/SHA256SUMS"
