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
# 版本唯一来源为 manifest；避免升级时打包名和校验脚本忘记同步。
version="$(sed -n 's/^version=//p' "$base/manifest")"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+-[0-9]+$ ]] || { echo "invalid FPK version: $version" >&2; exit 1; }
filename="Watch6Gateway-${version}-x86-unsigned.fpk"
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
bash "$base/scripts/validate-fpk-layout.sh" "$project" "$version"
bash "$base/scripts/smoke-native.sh" "$project"
(cd "$project" && "$pack" build --nosign)
mapfile -t pkgs < <(find "$stage" -type f -name '*.fpk')
[[ "${#pkgs[@]}" -eq 1 ]] || { echo "expected exactly one FPK" >&2; exit 1; }
cp "${pkgs[0]}" "$out/$filename"
(cd "$out" && sha256sum "$filename" > SHA256SUMS.txt)
