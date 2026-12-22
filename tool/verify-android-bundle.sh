#!/bin/bash
# Reuse the project's Gradle dependency cache, without downloading or executing the AAB.
set -euo pipefail
[[ $# == 1 && -f $1 ]] || { echo 'Usage: bash tool/verify-android-bundle.sh app.aab' >&2; exit 2; }
root=$(cd "$(dirname "$0")/.." && pwd)
version=$(awk '$1=="version:" {print $2}' "$root/pubspec.yaml")
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+\+[0-9]+$ ]]
cache="${GRADLE_USER_HOME:-$HOME/.gradle}/caches/modules-2/files-2.1"
aapt=("$cache"/com.android.tools.build/aapt2-proto/8.11.1-*/*/aapt2-proto-8.11.1-*.jar)
proto=("$cache"/com.google.protobuf/protobuf-java/3.25.5/*/protobuf-java-3.25.5.jar)
[[ -f ${aapt[0]} && -f ${proto[0]} ]] || { echo 'Missing AAPT2/protobuf dependencies; build with the pinned Gradle plugin first.' >&2; exit 2; }
unzip -tq "$1"
java -cp "${aapt[0]}:${proto[0]}" "$root/tool/VerifyBundle.java" "$1" "$version"
shasum -a 256 "$1"
