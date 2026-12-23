#!/bin/bash
# Validate the signing policy of every slice, not just the host architecture.
set -euo pipefail
app=${1:?Expected .app}
mode=${2:?Expected local or notarize}
[[ $mode == local || $mode == notarize ]] || exit 2
codesign --verify --deep --strict --all-architectures "$app"
archs=$(lipo -archs "$app/Contents/MacOS/听澜")
[[ -n $archs ]]
team=''
for cpu in $archs; do
  for bundle in "$app" "$app"/Contents/Frameworks/*.framework; do
    details=$(codesign -d --arch "$cpu" --verbose=4 "$bundle" 2>&1)
    flags=$(awk '/^CodeDirectory / {print; exit}' <<< "$details")
    [[ $flags == *flags=* ]] || exit 1
    if [[ $mode == local ]]; then
      if [[ $details != *Signature=adhoc* || $flags == *runtime* || $flags == *library-validation* ]]; then
        echo "Invalid local signature: $bundle ($cpu); ad hoc code cannot use team-based library validation" >&2
        exit 1
      fi
    else
      signer=$(sed -n 's/^TeamIdentifier=//p' <<< "$details")
      [[ -n $team ]] || team=$signer
      if [[ $details != *'Authority=Developer ID Application:'* || $flags != *runtime* || ! $signer =~ ^[A-Z0-9]{10}$ || $signer != "$team" ]]; then
        echo "Invalid Developer ID, runtime or team: $bundle ($cpu)" >&2
        exit 1
      fi
    fi
  done
done
