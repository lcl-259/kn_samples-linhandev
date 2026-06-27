#!/usr/bin/env bash
# Shared DevEco / hdc / hvigor helpers (sourced by harmonyApp scripts).
set -euo pipefail

DEVECO="${devEcoStudioDir:-/Applications/DevEco-Studio.app}"
NODE_HOME="$DEVECO/Contents/tools/node"
DEVECO_SDK_HOME="$DEVECO/Contents/sdk"
HDC="$DEVECO_SDK_HOME/default/openharmony/toolchains/hdc"
HVIGOR="$DEVECO/Contents/tools/hvigor/bin/hvigorw.js"

ROOT="${HARMONY_DEV_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)}"
HARMONY_APP="$ROOT/harmonyApp"
ENTRY_OUT="$HARMONY_APP/entry/build/default/outputs/default"

BUNDLE="$(grep '"bundleName"' "$HARMONY_APP/AppScope/app.json5" | sed -n 's/.*"bundleName"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
ABILITY="${abilityName:-EntryAbility}"

export NODE_HOME DEVECO_SDK_HOME
export PATH="$NODE_HOME/bin:${PATH:-}"

require_device() {
  if ! "$HDC" list targets 2>/dev/null | tr -d '\r' | grep -q .; then
    echo "error: no hdc device/emulator connected" >&2
    exit 1
  fi
}

require_deveco() {
  [[ -d "$DEVECO" ]] || { echo "error: DevEco Studio not found at $DEVECO (set devEcoStudioDir in gradle.properties)" >&2; exit 1; }
}

hvigorw() {
  require_deveco
  (cd "$HARMONY_APP" && "$NODE_HOME/bin/node" "$HVIGOR" "$@" --analyze=false)
}

hdc() {
  "$HDC" "$@"
}
