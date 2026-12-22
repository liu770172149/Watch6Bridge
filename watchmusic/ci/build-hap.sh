#!/usr/bin/env bash
# Build an unsigned HAP with the owner-supplied official Linux CLI.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${DEVECO_CLI_HOME:?Set DEVECO_CLI_HOME to the extracted official command-line-tools directory}"
export DEVECO_SDK_HOME="$DEVECO_CLI_HOME/sdk"
export PATH="$DEVECO_CLI_HOME/bin:$DEVECO_CLI_HOME/tool/node/bin:$DEVECO_CLI_HOME/node/bin:$DEVECO_CLI_HOME/hvigor/bin:$DEVECO_CLI_HOME/ohpm/bin:$PATH"
test -d "$DEVECO_SDK_HOME/default/openharmony"
test -d "$DEVECO_SDK_HOME/default/hms" || test -d "$DEVECO_SDK_HOME/default/harmonyos" || echo 'Check proprietary HarmonyOS SDK component layout during build'
java -version
node --version
ohpm --version
hvigor_version="$(hvigorw -v)"
printf '%s\n' "$hvigor_version"
if ! grep -Eq '(^|[^0-9])6\.26\.22([^0-9]|$)' <<<"$hvigor_version"; then
  echo 'Expected Hvigor 6.26.22 (CLI 26.0.1.450)' >&2
  exit 1
fi
# Never replace a developer's signing configuration silently.
if [[ -e build-profile.json5 ]]; then
  echo 'Use a clean checkout without a local signed build-profile.json5' >&2
  exit 1
fi
cp build-profile.json5.example build-profile.json5
trap 'rm -f build-profile.json5' EXIT
if [[ ! -f "$HOME/.npmrc" ]]; then
  printf 'registry=https://registry.npmjs.org/\n' > "$HOME/.npmrc"
fi
ohpm install --all
hvigorw assembleHap --mode module -p product=default -p buildMode=debug --no-daemon
# No signed artifacts, profiles, SDK files, logs or credential material are uploaded.
out="${HAP_OUTPUT_DIR:-$PWD/build/ci-hap}"
mkdir -p "$out"
shopt -s nullglob
haps=(entry/build/default/outputs/default/*-unsigned.hap)
if [[ "${#haps[@]}" != 1 ]]; then
  echo 'Expected exactly one unsigned entry HAP' >&2
  exit 1
fi
unzip -tq "${haps[0]}"
cp "${haps[0]}" "$out/Watch6Bridge-Music-unsigned.hap"
(cd "$out" && sha256sum Watch6Bridge-Music-unsigned.hap > SHA256SUMS.txt)
echo 'Unsigned HAP built; device signing and installation remain separate.'
