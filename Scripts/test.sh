#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT_DIR}"

bash "${ROOT_DIR}/Scripts/build-rust.sh" --test

EXTRA_ARGS=("$@")

if [[ -z "${SDKROOT:-}" ]] && [[ "$(xcode-select -p 2>/dev/null || true)" == "/Library/Developer/CommandLineTools" ]]; then
  CANDIDATE_SDK="$(find /Library/Developer/CommandLineTools/SDKs -maxdepth 1 -type d -name 'MacOSX26.*.sdk' 2>/dev/null | sort -V | tail -n 1 || true)"
  if [[ -n "${CANDIDATE_SDK}" ]]; then
    export SDKROOT="${CANDIDATE_SDK}"
    echo "==> Using SDKROOT=${SDKROOT}"
  fi
fi

PLUGIN_DIR="$(find /Library/Developer/CommandLineTools -name '*TestingMacros*' 2>/dev/null | head -n 1 | xargs -I{} dirname {} || true)"
if [[ -n "${PLUGIN_DIR}" ]]; then
  swift test -Xswiftc -plugin-path -Xswiftc "${PLUGIN_DIR}" ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"}
else
  swift test ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"}
fi
