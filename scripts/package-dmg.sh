#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="EnvLauncher"
VERSION_STR="${VERSION:-$(tr -d '[:space:]' < "${PROJECT_DIR}/VERSION")}"
ARCH_MODE="arm64"
DIST_DIR="${PROJECT_DIR}/dist"
DMG_NAME="${APP_NAME}-v${VERSION_STR}-macOS14+-${ARCH_MODE}.dmg"
DMG_PATH="${DIST_DIR}/${DMG_NAME}"

# Build .app first unless explicitly skipped
if [[ "${SKIP_BUILD:-0}" != "1" ]]; then
  VERSION="${VERSION_STR}" bash "${PROJECT_DIR}/build.sh"
fi

APP_BUNDLE="${PROJECT_DIR}/build/${APP_NAME}.app"
if [[ ! -d "${APP_BUNDLE}" ]]; then
  echo "错误：找不到 ${APP_BUNDLE}" >&2
  exit 1
fi

# Detach any stale mounted DMG volumes to avoid Resource busy errors
for vol in "/Volumes/${APP_NAME}"*; do
  if [[ -d "${vol}" ]]; then
    echo "==> 检测到已挂载旧卷 ${vol}，正在自动推出..."
    hdiutil detach "${vol}" -force >/dev/null 2>&1 || true
  fi
done

mkdir -p "${DIST_DIR}"

# Isolate staging folder and temporary DMG output directory
STAGE_DIR="$(mktemp -d /tmp/envlauncher-stage.XXXXXX)"
TMP_OUT_DIR="$(mktemp -d /tmp/envlauncher-dmgout.XXXXXX)"
TMP_DMG="${TMP_OUT_DIR}/${DMG_NAME}"
trap 'rm -rf "${STAGE_DIR}" "${TMP_OUT_DIR}"' EXIT

cp -R "${APP_BUNDLE}" "${STAGE_DIR}/${APP_NAME}.app"
ln -s /Applications "${STAGE_DIR}/Applications"

echo "==> 正在创建 DMG: ${DMG_PATH}"
for attempt in 1 2 3; do
  rm -f "${TMP_DMG}"
  if hdiutil create \
    -volname "${APP_NAME} v${VERSION_STR}" \
    -srcfolder "${STAGE_DIR}" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "${TMP_DMG}"; then
    break
  fi
  if [[ "${attempt}" -eq 3 ]]; then
    echo "错误：DMG 创建失败（已重试 3 次）。" >&2
    exit 1
  fi
  echo "==> hdiutil 暂时繁忙，2 秒后重试 (${attempt}/3)..."
  sleep 2
done

if [[ ! -s "${TMP_DMG}" ]]; then
  echo "错误：生成的 DMG 文件为空或不存在：${TMP_DMG}" >&2
  exit 1
fi

mv -f "${TMP_DMG}" "${DMG_PATH}"
(cd "${DIST_DIR}" && shasum -a 256 "${DMG_NAME}" > "${DMG_NAME}.sha256")
echo "==> DMG 打包完成: ${DMG_PATH}"
ls -lh "${DMG_PATH}"
cat "${DMG_PATH}.sha256"
