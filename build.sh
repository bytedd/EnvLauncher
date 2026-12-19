#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

APP_NAME="EnvLauncher"
VERSION_STR="${VERSION:-$(tr -d '[:space:]' < VERSION 2>/dev/null || echo '1.0.0')}"
BUILD_NUM="${BUILD_NUMBER:-1}"
ARCH_MODE="arm64"
BUILD_DIR="$SCRIPT_DIR/build"
APP_BUNDLE="$BUILD_DIR/${APP_NAME}.app"
STAGING_BUNDLE="$BUILD_DIR/.${APP_NAME}.staging.app"
CONTENTS_DIR="$STAGING_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

SHARED_SOURCES=(
  "$SCRIPT_DIR/Sources/Shared/EnvLauncherSchema.swift"
)

SHIM_SOURCES=(
  "${SHARED_SOURCES[@]}"
  "$SCRIPT_DIR/Shim/EnvLauncherShim.swift"
)

APP_SOURCES=(
  "${SHARED_SOURCES[@]}"
  "$SCRIPT_DIR/Sources/Storage/ProfileStore.swift"
  "$SCRIPT_DIR/Sources/Core/AppIconCache.swift"
  "$SCRIPT_DIR/Sources/Core/RunningAppMonitor.swift"
  "$SCRIPT_DIR/Sources/Core/OperationLogTracker.swift"
  "$SCRIPT_DIR/Sources/Core/AppContainer.swift"
  "$SCRIPT_DIR/Sources/Engine/AppDiscovery.swift"
  "$SCRIPT_DIR/Sources/Engine/IsolatedLauncher.swift"
  "$SCRIPT_DIR/Sources/Engine/WrapperGenerator.swift"
  "$SCRIPT_DIR/Sources/Engine/DockManager.swift"
  "$SCRIPT_DIR/Sources/UI/Models/UIModels.swift"
  "$SCRIPT_DIR/Sources/UI/ViewModels/MainViewModel.swift"
  "$SCRIPT_DIR/Sources/UI/ViewModels/MainViewModel+LaunchAndDock.swift"
  "$SCRIPT_DIR/Sources/UI/Components/ControlPills.swift"
  "$SCRIPT_DIR/Sources/UI/Components/SidebarRows.swift"
  "$SCRIPT_DIR/Sources/UI/Components/EnvVariableRow.swift"
  "$SCRIPT_DIR/Sources/UI/Sheets/AppPickerSheet.swift"
  "$SCRIPT_DIR/Sources/UI/Sheets/BatchImportSheet.swift"
  "$SCRIPT_DIR/Sources/UI/Sheets/OperationLogSheet.swift"
  "$SCRIPT_DIR/Sources/UI/GlobalVariablesView.swift"
  "$SCRIPT_DIR/Sources/UI/ContentView.swift"
  "$SCRIPT_DIR/Sources/UI/ProfileEditorView.swift"
  "$SCRIPT_DIR/Sources/App/AppDelegate.swift"
  "$SCRIPT_DIR/Sources/App/CLIRouter.swift"
  "$SCRIPT_DIR/Sources/SelfTest.swift"
  "$SCRIPT_DIR/Sources/main.swift"
)

cleanup_staging() {
  rm -rf "$STAGING_BUNDLE"
}
trap cleanup_staging EXIT

if [[ ! -f "$SCRIPT_DIR/Resources/AppIcon.icns" ]]; then
  bash "$SCRIPT_DIR/scripts/generate-icon.sh" "$SCRIPT_DIR/Resources/AppIcon.icns"
fi

echo "==> Building ${APP_NAME} v${VERSION_STR} (build ${BUILD_NUM}, arch=${ARCH_MODE}, WMO)..."
rm -rf "$STAGING_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

echo "  -> Compiling EnvLauncherShim (${ARCH_MODE}, -O -whole-module-optimization)..."
swiftc \
  -O \
  -whole-module-optimization \
  -warnings-as-errors \
  -target "${ARCH_MODE}-apple-macosx14.0" \
  -framework AppKit \
  -framework Foundation \
  "${SHIM_SOURCES[@]}" \
  -o "$RESOURCES_DIR/EnvLauncherShim"

echo "  -> Compiling ${APP_NAME} (${ARCH_MODE}, -O -whole-module-optimization)..."
swiftc \
  -O \
  -whole-module-optimization \
  -warnings-as-errors \
  -target "${ARCH_MODE}-apple-macosx14.0" \
  -framework AppKit \
  -framework SwiftUI \
  -framework Foundation \
  -framework UniformTypeIdentifiers \
  "${APP_SOURCES[@]}" \
  -o "$MACOS_DIR/$APP_NAME"

chmod 755 "$RESOURCES_DIR/EnvLauncherShim" "$MACOS_DIR/$APP_NAME"

# Copy Info.plist & AppIcon.icns
cp "$SCRIPT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION_STR}" "$CONTENTS_DIR/Info.plist" >/dev/null 2>&1 || true
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD_NUM}" "$CONTENTS_DIR/Info.plist" >/dev/null 2>&1 || true
cp "$SCRIPT_DIR/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"

# Ad-hoc sign and verify staged bundle BEFORE touching the live EnvLauncher.app
echo "  -> Signing staged ${APP_NAME}.app (ad-hoc)..."
codesign --force --deep --sign - "$STAGING_BUNDLE" >/dev/null 2>&1
codesign --verify --deep --strict "$STAGING_BUNDLE"

# Run built-in self-test on staged bundle before atomic swap
echo "  -> Running built-in self-test & performance benchmarks..."
"$MACOS_DIR/$APP_NAME" --self-test

# Atomic swap into final build/EnvLauncher.app so a running instance never loses EnvLauncherShim mid-build
rm -rf "$APP_BUNDLE"
mv "$STAGING_BUNDLE" "$APP_BUNDLE"

echo "==> Build succeeded: $APP_BUNDLE"
