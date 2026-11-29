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
#   2. pkgbuild --component 生成组件包，--install-location /Applications，
#      并嵌入 Scripts/preinstall（退出旧实例）；
#   3. productbuild --synthesize 生成 Distribution 模板，显式注入
#      <title>Talkroom</title>（安装器窗口标题），再用 productbuild --distribution
#      合成最终分发包。
#
# 为什么必须显式写 Distribution 的 title：
#   直接 productbuild --package 合成时生成的 Distribution 不含 <title>，
#   安装器窗口标题为空（显示「安装器」而非「欢迎使用"Talkroom"安装器」）。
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

# ── 4. Distribution：synthesize 模板 + 注入安装器标题 ──────────────────
DIST_DIR="${WORK_DIR}/distribution"
rm -rf "${DIST_DIR}"
mkdir -p "${DIST_DIR}"
COMPONENT_NAME="$(basename "${COMPONENT_PKG}")"
cp "${COMPONENT_PKG}" "${DIST_DIR}/${COMPONENT_NAME}"

RAW_DIST="${DIST_DIR}/Distribution.raw"
DIST_XML="${DIST_DIR}/Distribution"

log "productbuild --synthesize → ${RAW_DIST}"
productbuild \
    --synthesize \
    --package "${DIST_DIR}/${COMPONENT_NAME}" \
    "${RAW_DIST}"

# 安装器窗口标题只认 Distribution 里的 <title>；模板默认没有该节点，
# 缺省时窗口标题为空，故在 <installer-gui-script> 后紧跟插入。
awk -v app="${APP_NAME}" '
    { print }
    !done && /<installer-gui-script/ { print "    <title>" app "</title>"; done = 1 }
' "${RAW_DIST}" > "${DIST_XML}"

if ! grep -q "<title>${APP_NAME}</title>" "${DIST_XML}"; then
    echo "[build-pkg] 错误: 未能向 Distribution 注入 <title>${APP_NAME}</title>" >&2
    exit 1
fi
log "Distribution title: ${APP_NAME}"

# ── 5. productbuild --distribution：合成最终分发包 ─────────────────────
log "productbuild --distribution → ${FINAL_PKG}"
productbuild \
    --distribution "${DIST_XML}" \
    --package-path "${DIST_DIR}" \
    "${FINAL_PKG}"

log "完成: ${FINAL_PKG} ($(du -h "${FINAL_PKG}" | awk '{print $1}'))"
echo "${FINAL_PKG}"
