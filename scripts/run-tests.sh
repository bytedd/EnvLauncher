#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$PROJECT_DIR"

echo "=== [1/6] Building EnvLauncher & Running Built-in Unit/Perf Tests ==="
bash "$PROJECT_DIR/build.sh"

APP_BUNDLE="$PROJECT_DIR/build/EnvLauncher.app"
APP_BIN="$APP_BUNDLE/Contents/MacOS/EnvLauncher"
SHIM_BIN="$APP_BUNDLE/Contents/Resources/EnvLauncherShim"

echo ""
echo "=== [2/6] Running Industrial Security, Concurrency, ARC-Leak & Scale Test Suite ==="
TMP_DIR="$(mktemp -d /tmp/envlauncher-industrial.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

ARCH="$(uname -m)"
swiftc \
  -O \
  -warnings-as-errors \
  -target "${ARCH}-apple-macosx14.0" \
  -framework AppKit \
  -framework SwiftUI \
  -framework Foundation \
  -framework UniformTypeIdentifiers \
  "$PROJECT_DIR/Sources/Shared/EnvLauncherSchema.swift" \
  "$PROJECT_DIR/Sources/Storage/ProfileStore.swift" \
  "$PROJECT_DIR/Sources/Core/AppIconCache.swift" \
  "$PROJECT_DIR/Sources/Core/RunningAppMonitor.swift" \
  "$PROJECT_DIR/Sources/Core/OperationLogTracker.swift" \
  "$PROJECT_DIR/Sources/Core/AppContainer.swift" \
  "$PROJECT_DIR/Sources/Engine/AppDiscovery.swift" \
  "$PROJECT_DIR/Sources/Engine/IsolatedLauncher.swift" \
  "$PROJECT_DIR/Sources/Engine/WrapperGenerator.swift" \
  "$PROJECT_DIR/Sources/Engine/DockManager.swift" \
  "$PROJECT_DIR/Sources/UI/Models/UIModels.swift" \
  "$PROJECT_DIR/Sources/UI/ViewModels/MainViewModel.swift" \
  "$PROJECT_DIR/Sources/UI/ViewModels/MainViewModel+LaunchAndDock.swift" \
  "$PROJECT_DIR/Tests/IndustrialTestSuite.swift" \
  -o "$TMP_DIR/IndustrialTestSuite"
"$TMP_DIR/IndustrialTestSuite"

echo ""
echo "=== [3/6] Verifying CLI Contract & Error Exit Codes ==="
"$APP_BIN" --help >/dev/null
"$APP_BIN" -h >/dev/null
"$APP_BIN" --list >/dev/null
if "$APP_BIN" --launch 2>/dev/null; then
  echo "  [FAIL] --launch without argument should fail" >&2
  exit 1
fi
if "$APP_BIN" --launch "__NON_EXISTENT_PROFILE_999__" 2>/dev/null; then
  echo "  [FAIL] --launch with unknown profile should fail" >&2
  exit 1
fi
echo "  [PASS] CLI contract (--help, -h, --list, error exit codes) verified."

echo ""
echo "=== [4/6] End-to-End Wrapper Dynamic Sync, Corrupt Fallback & Full-Tree Target Signature Invariance ==="
PROBE_APP="$TMP_DIR/ProbeTarget.app"
mkdir -p "$PROBE_APP/Contents/MacOS" "$PROBE_APP/Contents/Resources"
cat <<'SWIFT' > "$TMP_DIR/ProbeTarget.swift"
import Foundation
exit(0)
SWIFT
swiftc -O "$TMP_DIR/ProbeTarget.swift" -o "$PROBE_APP/Contents/MacOS/ProbeTarget"
chmod 755 "$PROBE_APP/Contents/MacOS/ProbeTarget"
cp "$PROJECT_DIR/Resources/AppIcon.icns" "$PROBE_APP/Contents/Resources/AppIcon.icns"

cat <<'PLIST' > "$PROBE_APP/Contents/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>ProbeTarget</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>com.local.envlauncher.probetarget</string>
    <key>CFBundleName</key><string>ProbeTarget</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
codesign --force --deep --sign - "$PROBE_APP" >/dev/null 2>&1

# Snapshot SHA-256 of EVERY file inside ProbeTarget.app
BEFORE_TREE_HASH="$(cd "$PROBE_APP" && find . -type f | sort | xargs shasum -a 256)"

CENTRAL_CFG="$TMP_DIR/profiles.json"
cat <<JSON > "$CENTRAL_CFG"
{
  "defaultWrapperDirectory": "$TMP_DIR",
  "profiles": [
    {
      "appPath": "$PROBE_APP",
      "bundleIdentifier": "com.local.envlauncher.probetarget",
      "id": "11111111-1111-1111-1111-111111111111",
      "name": "ProbeTarget",
      "runningBehavior": "prompt_restart",
      "updatedAt": "2026-12-19T00:00:00Z",
      "variables": [
        {
          "id": "22222222-2222-2222-2222-222222222222",
          "isEnabled": true,
          "isSecret": false,
          "key": "ONLY_FOR_PROBE_APP",
          "note": "live synced",
          "value": "LIVE_SYNCED_VALUE"
        },
        {
          "id": "33333333-3333-3333-3333-333333333333",
          "isEnabled": false,
          "isSecret": false,
          "key": "DISABLED_VAR",
          "note": "must be excluded",
          "value": "SHOULD_NOT_APPEAR"
        }
      ]
    }
  ],
  "schemaVersion": 1
}
JSON

WRAPPER_APP="$TMP_DIR/ProbeTarget (Env).app"
mkdir -p "$WRAPPER_APP/Contents/MacOS" "$WRAPPER_APP/Contents/Resources"
cp "$SHIM_BIN" "$WRAPPER_APP/Contents/MacOS/EnvLauncherShim"
chmod 755 "$WRAPPER_APP/Contents/MacOS/EnvLauncherShim"

cat <<JSON > "$WRAPPER_APP/Contents/Resources/launcher-config.json"
{
  "centralConfigPath": "$CENTRAL_CFG",
  "fallbackVariables": {
    "ONLY_FOR_PROBE_APP": "OLD_FALLBACK_VALUE"
  },
  "profileId": "11111111-1111-1111-1111-111111111111",
  "profileName": "ProbeTarget",
  "runningBehavior": "prompt_restart",
  "schemaVersion": 1,
  "targetAppPath": "$PROBE_APP",
  "targetBundleIdentifier": "com.local.envlauncher.probetarget"
}
JSON
chmod 600 "$WRAPPER_APP/Contents/Resources/launcher-config.json"

cat <<'PLIST' > "$WRAPPER_APP/Contents/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>EnvLauncherShim</string>
    <key>CFBundleIdentifier</key><string>com.local.envlauncher.wrapper.probe</string>
    <key>CFBundleName</key><string>ProbeTarget (Env)</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
codesign --force --deep --sign - "$WRAPPER_APP" >/dev/null 2>&1

# Scenario A: Dynamic sync + disabled var exclusion
RESOLVED_JSON="$(ENVLAUNCHER_NO_UI=1 "$WRAPPER_APP/Contents/MacOS/EnvLauncherShim" --print-resolved)"
[[ "$RESOLVED_JSON" == *"LIVE_SYNCED_VALUE"* ]] || { echo "  [FAIL] Missing LIVE_SYNCED_VALUE" >&2; exit 1; }
[[ "$RESOLVED_JSON" != *"SHOULD_NOT_APPEAR"* ]] || { echo "  [FAIL] Disabled var leaked" >&2; exit 1; }
echo "  [PASS] Wrapper dynamically synced active vars and excluded disabled vars."

# Scenario B: Corrupted central config falls back cleanly
echo "{broken json" > "$CENTRAL_CFG"
CORRUPT_FALLBACK="$(ENVLAUNCHER_NO_UI=1 "$WRAPPER_APP/Contents/MacOS/EnvLauncherShim" --print-resolved)"
[[ "$CORRUPT_FALLBACK" == *"OLD_FALLBACK_VALUE"* ]] || { echo "  [FAIL] Corrupt fallback failed" >&2; exit 1; }
echo "  [PASS] Wrapper safely fell back when central config was corrupted."

# Scenario C: Missing central config falls back cleanly
rm -f "$CENTRAL_CFG"
MISSING_FALLBACK="$(ENVLAUNCHER_NO_UI=1 "$WRAPPER_APP/Contents/MacOS/EnvLauncherShim" --print-resolved)"
[[ "$MISSING_FALLBACK" == *"OLD_FALLBACK_VALUE"* ]] || { echo "  [FAIL] Missing fallback failed" >&2; exit 1; }
echo "  [PASS] Wrapper safely fell back when central config was deleted."

# Scenario D: Missing launcher-config.json fails fast with exit 1 (no hang)
rm -f "$WRAPPER_APP/Contents/Resources/launcher-config.json"
if ENVLAUNCHER_NO_UI=1 "$WRAPPER_APP/Contents/MacOS/EnvLauncherShim" --print-resolved 2>/dev/null; then
  echo "  [FAIL] Missing launcher-config.json should return non-zero" >&2
  exit 1
fi
echo "  [PASS] Missing launcher-config.json exits cleanly with code 1."

# Scenario E: Zero global launchctl leakage
GLOBAL_VAL="$(launchctl getenv ONLY_FOR_PROBE_APP 2>/dev/null || true)"
[[ -z "$GLOBAL_VAL" ]] || { echo "  [FAIL] Global launchctl leaked: $GLOBAL_VAL" >&2; exit 1; }
echo "  [PASS] Global launchctl environment has zero leakage."

# Scenario F: Byte-for-byte full-tree invariance of target app + strict codesign
AFTER_TREE_HASH="$(cd "$PROBE_APP" && find . -type f | sort | xargs shasum -a 256)"
codesign --verify --deep --strict "$PROBE_APP"
[[ "$BEFORE_TREE_HASH" == "$AFTER_TREE_HASH" ]] || { echo "  [FAIL] Target app file tree mutated!" >&2; exit 1; }
echo "  [PASS] Target .app entire file tree & strict code signature are 100% untouched."

echo ""
echo "=== [5/6] Binary, Dynamic Dependency & Flat-Icon Policy Audit ==="
plutil -lint "$APP_BUNDLE/Contents/Info.plist" >/dev/null
codesign --verify --deep --strict "$APP_BUNDLE"

for bin in "$APP_BIN" "$SHIM_BIN"; do
  NON_SYS="$(otool -L "$bin" | grep -v ':$' | awk '{print $1}' | grep -Ev '^(/System/Library/|/usr/lib/)' || true)"
  if [[ -n "$NON_SYS" ]]; then
    echo "  [FAIL] Non-system dynamic dependency found in $bin: $NON_SYS" >&2
    exit 1
  fi
done
echo "  [PASS] 0 third-party dynamic library dependencies (100% native macOS frameworks)."

# Verify flat icon policy: zero gradient APIs in generate-icon.sh & valid ICNS magic header
if grep -Eq 'NSGradient|CGGradient|LinearGradient|RadialGradient' "$PROJECT_DIR/scripts/generate-icon.sh"; then
  echo "  [FAIL] Gradient API found in scripts/generate-icon.sh!" >&2
  exit 1
fi
ICNS_MAGIC="$(head -c 4 "$PROJECT_DIR/Resources/AppIcon.icns")"
[[ "$ICNS_MAGIC" == "icns" ]] || { echo "  [FAIL] Invalid AppIcon.icns header" >&2; exit 1; }
echo "  [PASS] Flat zero-gradient icon policy & ICNS binary header verified."

echo ""
echo "=== [6/6] Shell Scripts & GitHub Actions Workflow Lint ==="
for shfile in "$PROJECT_DIR/build.sh" "$PROJECT_DIR"/scripts/*.sh; do
  bash -n "$shfile"
done
# Zero-dependency workflow validation (no external PyPI packages required)
grep -q '^name:' "$PROJECT_DIR/.github/workflows/build-dmg.yml"
grep -q 'package-dmg.sh' "$PROJECT_DIR/.github/workflows/build-dmg.yml"
grep -q 'softprops/action-gh-release' "$PROJECT_DIR/.github/workflows/build-dmg.yml"
echo "  [PASS] All shell scripts & .github/workflows/build-dmg.yml passed lint."

echo ""
echo "ALL INDUSTRIAL-GRADE PRODUCTION TESTS PASSED!"
