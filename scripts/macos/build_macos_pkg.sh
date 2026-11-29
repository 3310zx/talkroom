#!/bin/bash
#
# Talkroom macOS pkg 安装包构建脚本
#
# 用途：
#   把 Release 的 Talkroom.app 打成 .pkg 安装包，双击后由 macOS 安装器直接
#   覆盖 /Applications/Talkroom.app（解决 dmg 拖拽覆盖时「应用正在使用 / 需先删旧版」的问题）。
#
# 流程：
#   1. 校验 Release 产物存在，读取其 CFBundleShortVersionString（沿用工程版本，不臆造）；
#   2. pkgbuild --component 生成组件包，--install-location /Applications；
#   3. productbuild 合成最终分发包，并嵌入 Scripts/preinstall（退出旧实例）。
#
# 明确不做：
#   - 不签名、不公证（签名/公证需 Developer ID 证书，另行处理）；
#   - 不在安装脚本中删除或迁移任何用户数据；
#   - 不修改工程源码、不改版本号。
#
# 用法：
#   scripts/macos/build_macos_pkg.sh            # 输出到 build/macos/pkg/
#   scripts/macos/build_macos_pkg.sh -o DIR     # 指定输出目录
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
cd "${PROJECT_ROOT}"

APP_NAME="Talkroom"
APP_PATH="${PROJECT_ROOT}/build/macos/Build/Products/Release/${APP_NAME}.app"
PKG_IDENTIFIER="com.example.llmChatApp.pkg"
SCRIPTS_DIR="${SCRIPT_DIR}/pkg_scripts"
WORK_DIR="${PROJECT_ROOT}/build/macos/pkg"

OUTPUT_DIR="${WORK_DIR}"
while getopts ":o:" opt; do
    case "${opt}" in
        o) OUTPUT_DIR="$OPTARG" ;;
        *) echo "用法: $0 [-o 输出目录]" >&2; exit 2 ;;
    esac
done

log() { echo "[build-pkg] $*"; }

# ── 1. 校验 Release 产物 ────────────────────────────────────────────────
if [ ! -d "${APP_PATH}" ]; then
    echo "[build-pkg] 错误: 未找到 Release 产物 ${APP_PATH}" >&2
    echo "[build-pkg] 请先执行: flutter build macos --release" >&2
    exit 1
fi

PLIST="${APP_PATH}/Contents/Info.plist"
if [ ! -f "${PLIST}" ]; then
    echo "[build-pkg] 错误: 缺少 Info.plist: ${PLIST}" >&2
    exit 1
fi

APP_VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "${PLIST}")"
APP_BUNDLE_ID="$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "${PLIST}")"
PUBSPEC_VERSION="$(awk '/^version:/ {print $2; exit}' pubspec.yaml | cut -d'+' -f1)"

log "Release app: ${APP_PATH}"
log "CFBundleShortVersionString: ${APP_VERSION}"
log "CFBundleIdentifier: ${APP_BUNDLE_ID}"
log "pubspec.yaml version: ${PUBSPEC_VERSION}"

if [ "${APP_VERSION}" != "${PUBSPEC_VERSION}" ]; then
    echo "[build-pkg] 警告: Release 产物版本 (${APP_VERSION}) 与 pubspec.yaml (${PUBSPEC_VERSION}) 不一致。" >&2
    echo "[build-pkg] 请先 flutter build macos --release 重建，避免产出版本错位。" >&2
    exit 1
fi

# ── 2. 校验安装脚本 ────────────────────────────────────────────────────
if [ ! -f "${SCRIPTS_DIR}/preinstall" ]; then
    echo "[build-pkg] 错误: 缺少安装前脚本 ${SCRIPTS_DIR}/preinstall" >&2
    exit 1
fi

mkdir -p "${WORK_DIR}" "${OUTPUT_DIR}"

# pkgbuild 要求脚本可执行；只改权限，不改内容。
chmod 755 "${SCRIPTS_DIR}/preinstall"

COMPONENT_PKG="${WORK_DIR}/${APP_NAME}-component-${APP_VERSION}.pkg"
FINAL_PKG="${OUTPUT_DIR}/talkroom_v${APP_VERSION}.pkg"

# ── 3. pkgbuild：组件包，安装位置 /Applications ────────────────────────
log "pkgbuild → ${COMPONENT_PKG}"
pkgbuild \
    --component "${APP_PATH}" \
    --install-location /Applications \
    --identifier "${PKG_IDENTIFIER}" \
    --version "${APP_VERSION}" \
    --ownership recommended \
    --scripts "${SCRIPTS_DIR}" \
    "${COMPONENT_PKG}"

# ── 4. productbuild：合成最终分发包 ────────────────────────────────────
log "productbuild → ${FINAL_PKG}"
productbuild \
    --package "${COMPONENT_PKG}" \
    --identifier "${PKG_IDENTIFIER}" \
    --version "${APP_VERSION}" \
    "${FINAL_PKG}"

log "完成: ${FINAL_PKG} ($(du -h "${FINAL_PKG}" | awk '{print $1}'))"
echo "${FINAL_PKG}"
