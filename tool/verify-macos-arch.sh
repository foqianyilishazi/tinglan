#!/bin/bash
set -euo pipefail
app=${1:?Expected .app}
case ${2:-} in
  arm64) archs=(arm64) ;;
  universal) archs=(arm64 x86_64) ;;
  *) exit 2 ;;
esac
fw="$app/Contents/Frameworks"
check() {
  local actual arch
  actual=$(lipo -archs "$1")
  for arch in "${archs[@]}"; do
    [[ " $actual " == *" $arch "* ]] || { echo "Missing $arch: $1" >&2; exit 1; }
  done
  [[ $(wc -w <<< "$actual") -eq ${#archs[@]} ]]
}
check "$app/Contents/MacOS/听澜"
for name in App FlutterMacOS openm_core; do check "$fw/$name.framework/$name"; done
for arch in "${archs[@]}"; do
  symbols=$(xcrun nm -arch "$arch" -gU "$fw/openm_core.framework/openm_core")
  for symbol in openm_call openm_free; do grep -Eq " _$symbol$" <<< "$symbols"; done
done
find "$app/Contents" -type f -print0 | while IFS= read -r -d '' binary; do
  kind=$(file -b "$binary")
  if [[ $kind == *Mach-O* ]]; then check "$binary"; echo "$2: ${binary#"$app/"}"; fi
done
