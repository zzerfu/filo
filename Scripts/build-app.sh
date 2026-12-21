#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="debug"
USE_SANDBOX=0
BUMP_BUILD=1
RUN_TESTS=0
OUT_DIR="${ROOT_DIR}/build"

usage() {
  cat <<'EOF'
Usage: Scripts/build-app.sh [options]

Options:
  --debug      Build Debug configuration (default)
  --release    Build Release configuration
  --sandbox    Sign with App Sandbox entitlements (Filo/App/Filo.entitlements)
  --no-bump    Do not increment CFBundleVersion in Filo/Resources/Info.plist
  --test       Run unit tests via Scripts/test.sh before packaging
  -h, --help   Show this help message

Environment:
  FILO_SIGN_IDENTITY  Code-signing identity (defaults to "ZzerFu Local Sign", falls back to ad-hoc "-")
  SDKROOT             Override macOS SDK path
EOF
}

for arg in "$@"; do
  case "$arg" in
    --release) CONFIG="release" ;;
    --debug) CONFIG="debug" ;;
    --sandbox) USE_SANDBOX=1 ;;
    --no-bump) BUMP_BUILD=0 ;;
    --test) RUN_TESTS=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown flag: $arg" >&2; usage >&2; exit 1 ;;
  esac
done

cd "${ROOT_DIR}"

# On macOS 27 CommandLineTools without full Xcode, SwiftUI's @State macro plugin is absent in the 27.x SDK;
# dynamically fall back to the newest installed 26.x SDK when Xcode is not active.
TARGET_SDK=""
if [[ -z "${SDKROOT:-}" ]] && [[ "$(xcode-select -p 2>/dev/null || true)" == "/Library/Developer/CommandLineTools" ]]; then
  CANDIDATE_SDK="$(find /Library/Developer/CommandLineTools/SDKs -maxdepth 1 -type d -name 'MacOSX26.*.sdk' 2>/dev/null | sort -V | tail -n 1 || true)"
  if [[ -n "${CANDIDATE_SDK}" ]]; then
    export SDKROOT="${CANDIDATE_SDK}"
    TARGET_SDK="$(basename "${CANDIDATE_SDK}" .sdk | sed 's/^MacOSX//')"
    echo "==> Using SDKROOT=${SDKROOT} (CommandLineTools workaround)"
  fi
elif [[ -n "${SDKROOT:-}" ]]; then
  TARGET_SDK="$(basename "${SDKROOT}" .sdk | sed -n 's/^MacOSX\([0-9.]*\)$/\1/p')"
fi

if [[ "${RUN_TESTS}" -eq 1 ]]; then
  echo "==> Running unit tests..."
  bash "${ROOT_DIR}/Scripts/test.sh"
fi

echo "==> Building Filo (${CONFIG})..."
swift build -c "${CONFIG}" --product Filo

PLIST_PATH="${ROOT_DIR}/Filo/Resources/Info.plist"
if [[ "${BUMP_BUILD}" -eq 1 ]]; then
  CURRENT_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "${PLIST_PATH}" 2>/dev/null || echo 0)"
  if ! [[ "${CURRENT_BUILD}" =~ ^[0-9]+$ ]]; then
    CURRENT_BUILD=0
  fi
  NEXT_BUILD=$((CURRENT_BUILD + 1))
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${NEXT_BUILD}" "${PLIST_PATH}"
  echo "==> Build number: ${CURRENT_BUILD} -> ${NEXT_BUILD}"
else
  CURRENT_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "${PLIST_PATH}" 2>/dev/null || echo 0)"
  echo "==> Build number unchanged: ${CURRENT_BUILD} (--no-bump)"
fi

BIN_PATH="$(swift build -c "${CONFIG}" --show-bin-path)/Filo"
APP_DIR="${OUT_DIR}/Filo.app"
CONTENTS_DIR="${APP_DIR}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

rm -rf "${APP_DIR}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

cp "${BIN_PATH}" "${MACOS_DIR}/Filo"
chmod +x "${MACOS_DIR}/Filo"

# Ensure Mach-O LC_BUILD_VERSION records the detected 26.x SDK so AppKit/SwiftUI enables native macOS 26 Liquid Glass.
if [[ -n "${TARGET_SDK}" ]] && command -v vtool >/dev/null 2>&1; then
  vtool -set-build-version macos 14.0 "${TARGET_SDK}" -replace \
    -output "${MACOS_DIR}/Filo" "${MACOS_DIR}/Filo"
  echo "==> Stamped Mach-O build version:"
  vtool -show-build "${MACOS_DIR}/Filo" | grep -E "minos|sdk" | sed 's/^/    /'
fi

cp "${PLIST_PATH}" "${CONTENTS_DIR}/Info.plist"

echo "==> Generating AppIcon.icns..."
ICONSET_DIR="${OUT_DIR}/Filo.iconset"
swift "${ROOT_DIR}/Scripts/generate-icon.swift" "${ICONSET_DIR}"
iconutil -c icns "${ICONSET_DIR}" -o "${RESOURCES_DIR}/AppIcon.icns"
rm -rf "${ICONSET_DIR}"

SIGN_IDENTITY="${FILO_SIGN_IDENTITY:-ZzerFu Local Sign}"
if [[ "${SIGN_IDENTITY}" != "-" ]] && ! security find-identity -v -p codesigning 2>/dev/null | grep -Fq "\"${SIGN_IDENTITY}\""; then
  echo "==> Signing identity '${SIGN_IDENTITY}' not found in Keychain; falling back to ad-hoc (-)"
  SIGN_IDENTITY="-"
fi

echo "==> Code signing Filo.app (identity='${SIGN_IDENTITY}', sandbox=${USE_SANDBOX})..."
if [[ "${USE_SANDBOX}" -eq 1 ]]; then
  codesign --force --deep --sign "${SIGN_IDENTITY}" --entitlements "${ROOT_DIR}/Filo/App/Filo.entitlements" "${APP_DIR}"
else
  codesign --force --deep --sign "${SIGN_IDENTITY}" "${APP_DIR}"
fi

echo "==> Done: ${APP_DIR}"
