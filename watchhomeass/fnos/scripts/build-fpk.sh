#!/bin/bash
# Build only a local-test unsigned FPK, with the official pinned fnpack.
set -euo pipefail
base="$(cd "$(dirname "$0")/.." && pwd)"
[[ $# == 3 ]] || { echo 'usage: build-fpk.sh <binary> <out-dir> <fnpack>' >&2; exit 2; }
binary="$(realpath "$1")"; mkdir -p "$2"; out="$(realpath "$2")"; pack="$(realpath "$3")"
stage="$(mktemp -d)"; trap 'rm -rf "$stage"' EXIT
(cd "$stage" && "$pack" create Watch6Gateway --without-ui true)
project="$stage/Watch6Gateway"
test -d "$project"
# Use official generated packaging scaffolding/icons, overlay only our native files.
cp "$base/manifest" "$project/manifest"
mkdir -p "$project/app/bin" "$project/cmd" "$project/config" "$project/wizard"
rm -rf "$project/app/docker"
mkdir -p "$project/app/ui/images"
cp "$project/ICON.PNG" "$project/app/ui/images/icon_64.png"
cp "$project/ICON_256.PNG" "$project/app/ui/images/icon_256.png"
cp -R "$base/app/." "$project/app/"
cp "$base/../gateway/config.yaml.example" "$project/app/config.yaml.example"
cp -R "$base/cmd/." "$project/cmd/"
cp -R "$base/config/." "$project/config/"
cp -R "$base/wizard/." "$project/wizard/"
install -m 0755 "$binary" "$project/app/bin/watch-gateway"
chmod 0755 "$project"/cmd/* "$project/app/bin/watch-gateway-admin"
bash "$base/scripts/validate-fpk-layout.sh" "$project"
bash "$base/scripts/smoke-native.sh" "$project"
(cd "$project" && "$pack" build --nosign)
mapfile -t pkgs < <(find "$stage" -type f -name '*.fpk')
[[ "${#pkgs[@]}" -eq 1 ]] || { echo "expected exactly one FPK" >&2; exit 1; }
cp "${pkgs[0]}" "$out/Watch6Gateway-0.1.0-2-x86-unsigned.fpk"
(cd "$out" && sha256sum Watch6Gateway-0.1.0-2-x86-unsigned.fpk > SHA256SUMS.txt)

