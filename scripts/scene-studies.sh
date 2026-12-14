#!/bin/bash
# Restore optional developer fixtures without touching the gallery or tracked Examples.
set -euo pipefail
cd "$(dirname "$0")/.."
source_commit=d661f796b353b131566c8ec5c46183394100425b
if ! git cat-file -e "$source_commit^{commit}" 2>/dev/null; then
    echo "Fetch the study archive first: git fetch origin codex/tango-3d" >&2
    exit 1
fi
mkdir -p .build
destination=.build/scene-studies
if [[ -e "$destination" ]]; then
    echo "$destination already exists. Move it aside before restoring the studies." >&2
    exit 1
fi
temp=$(mktemp -d .build/scene-studies.XXXXXXXX)
trap 'rm -rf "$temp"' EXIT
git archive "$source_commit" Examples/{Alpine,Bonsai,BonsaiPortrait,BonsaiStudio,Cloudline,ExplodedView,InteractiveGlobe,MarblePlayground,MaterialStudy,MechanicalKeyboard,Midnight,MountainDrive,ProductStudio,RayRoom}.tango | tar -xf - -C "$temp"
mv "$temp" "$destination"
echo "Restored optional scenes in $destination/Examples"
