#!/usr/bin/env bash
# Run on Ubuntu 24.04 amd64 with the Flutter Linux toolchain and libmpv-dev.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $(uname -sm) == 'Linux x86_64' ]]
version=$(awk '/^version:/ {print $2}' pubspec.yaml)
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+\+[0-9]+$ ]]
flutter build linux --release
bundle=build/linux/x64/release/bundle
for item in openm lib/libflutter_linux_gtk.so lib/libapp.so lib/libopenm_core.so data/icudtl.dat data/flutter_assets/assets/brand/tinglan.png; do
  test -s "$bundle/$item" || { echo "Missing: $item" >&2; exit 1; }
done
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/DEBIAN" "$stage/opt/tinglan" "$stage/usr/share/applications" build/installers
cp -a "$bundle/." "$stage/opt/tinglan/"
install -Dm644 assets/brand/tinglan.png "$stage/usr/share/pixmaps/tinglan.png"
cat > "$stage/DEBIAN/control" <<EOF
Package: tinglan
Version: $version
Architecture: amd64
Maintainer: Tinglan <foqianyilishazi@users.noreply.github.com>
Depends: libgtk-3-0t64, libmpv2, libsqlite3-0, libstdc++6, libgl1, zenity
Description: Tinglan personal music player
EOF
cat > "$stage/usr/share/applications/app.openm.openm.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Tinglan
Name[zh_CN]=听澜
Exec=/opt/tinglan/openm
Icon=tinglan
Categories=AudioVideo;Audio;Player;
Terminal=false
EOF
chmod 755 "$stage" "$stage/DEBIAN"
out="build/installers/Tinglan-$version-amd64.deb"
dpkg-deb --root-owner-group --build "$stage" "$out"
dpkg-deb --info "$out"
dpkg-deb --contents "$out" >/dev/null
sha256sum "$out"
