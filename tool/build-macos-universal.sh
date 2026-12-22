#!/bin/bash
# Run from a toolchain with both Darwin Rust targets installed.
set -euo pipefail
cd "$(dirname "$0")/.."
for arch in aarch64 x86_64; do
  dir=$(rustc --print target-libdir --target "$arch-apple-darwin")
  [[ -d $dir ]] || { echo "Missing $arch-apple-darwin Rust target" >&2; exit 2; }
done
stage=$(mktemp -d "${PI_SCRATCH_DIR:-${TMPDIR:-/tmp}}/universal.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
# Some Xcode versions accept only one architecture per -verify_arch.
cat > "$stage/lipo" <<'SH'
#!/bin/bash
set -e
if [[ $# == 4 && $2 == -verify_arch ]]; then
  /usr/bin/lipo "$1" -verify_arch "$3"
  exec /usr/bin/lipo "$1" -verify_arch "$4"
fi
exec /usr/bin/lipo "$@"
SH
chmod 700 "$stage/lipo"
export PATH="$stage:$PATH"
# Xcode prepends its own toolchain to PATH before invoking Flutter's Bash script.
printf 'export PATH=%q:"$PATH"\n' "$stage" > "$stage/bash-env"
flutter build macos --release --config-only --no-pub
xcodebuild -workspace macos/Runner.xcworkspace -scheme Runner -configuration Release \
  -destination 'generic/platform=macOS' ONLY_ACTIVE_ARCH=NO ARCHS='arm64 x86_64' \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO PATH="$PATH" BASH_ENV="$stage/bash-env" \
  BUILD_DIR="$PWD/build/macos/Build/Products" -quiet build
bash tool/verify-macos-arch.sh build/macos/Build/Products/Release/听澜.app universal
