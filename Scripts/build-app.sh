#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="debug"
USE_SANDBOX=0
OUT_DIR="${ROOT_DIR}/build"

for arg in "$@"; do
  case "$arg" in
    --release) CONFIG="release" ;;
    --debug) CONFIG="debug" ;;
    --sandbox) USE_SANDBOX=1 ;;
    *) echo "Unknown flag: $arg" >&2; exit 1 ;;
  esac
done

echo "==> Building Filo (${CONFIG})..."
cd "${ROOT_DIR}"

PLIST_PATH="${ROOT_DIR}/Filo/Resources/Info.plist"
CURRENT_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "${PLIST_PATH}" 2>/dev/null || echo 0)"
if ! [[ "${CURRENT_BUILD}" =~ ^[0-9]+$ ]]; then
  CURRENT_BUILD=0
fi
NEXT_BUILD=$((CURRENT_BUILD + 1))
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${NEXT_BUILD}" "${PLIST_PATH}"
echo "==> Build number: ${CURRENT_BUILD} -> ${NEXT_BUILD}"

# On macOS 27 CommandLineTools without full Xcode, SwiftUI's @State macro plugin is absent in the 27.2 SDK;
# fall back automatically to an installed 26.x SDK when Xcode is not active.
TARGET_SDK="26.5"
if [[ -z "${SDKROOT:-}" ]] && [[ "$(xcode-select -p 2>/dev/null)" == "/Library/Developer/CommandLineTools" ]]; then
  if [[ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ]]; then
    export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
    echo "==> Using SDKROOT=${SDKROOT} (CommandLineTools workaround)"
  fi
fi

swift build -c "${CONFIG}" --product Filo

BIN_PATH="$(swift build -c "${CONFIG}" --show-bin-path)/Filo"
APP_DIR="${OUT_DIR}/Filo.app"
CONTENTS_DIR="${APP_DIR}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

rm -rf "${APP_DIR}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

cp "${BIN_PATH}" "${MACOS_DIR}/Filo"
chmod +x "${MACOS_DIR}/Filo"

# Ensure Mach-O LC_BUILD_VERSION records SDK 26.5 so AppKit/SwiftUI enables native macOS 26 Liquid Glass.
# (swiftbuild with CommandLineTools can stamp sdk=minos=14.0 instead of the actual SDK version.)
if command -v vtool >/dev/null 2>&1; then
  vtool -set-build-version macos 14.0 "${TARGET_SDK}" -replace \
    -output "${MACOS_DIR}/Filo" "${MACOS_DIR}/Filo"
  echo "==> Stamped Mach-O build version:"
  vtool -show-build "${MACOS_DIR}/Filo" | grep -E "minos|sdk" | sed 's/^/    /'
fi

cp "${ROOT_DIR}/Filo/Resources/Info.plist" "${CONTENTS_DIR}/Info.plist"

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
