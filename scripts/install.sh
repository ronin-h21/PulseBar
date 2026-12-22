#!/usr/bin/env bash
set -euo pipefail

REPO="ronin-h21/PulseBar"
APP_NAME="PulseBar.app"
INSTALL_DIR="/Applications"
TMP_DIR="$(mktemp -d)"

cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

echo "==> 正在获取 ${REPO} 最新正式版信息..."
RELEASE_JSON="$(curl -fsSL "https://api.github.com/repos/${REPO}/releases/latest")"
TAG="$(printf '%s' "$RELEASE_JSON" | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
if [ -z "$TAG" ]; then
  echo "错误：无法获取最新 Release 版本号，请检查网络或访问 https://github.com/${REPO}/releases" >&2
  exit 1
fi
VERSION="${TAG#v}"
ZIP_NAME="PulseBar-${VERSION}-arm64.zip"
BASE_URL="https://github.com/${REPO}/releases/download/${TAG}"

echo "==> 正在下载 ${ZIP_NAME} (${TAG})..."
curl -fL --progress-bar "${BASE_URL}/${ZIP_NAME}" -o "${TMP_DIR}/${ZIP_NAME}"
curl -fsSL "${BASE_URL}/SHA256SUMS.txt" -o "${TMP_DIR}/SHA256SUMS.txt"

echo "==> 校验 SHA-256 完整性..."
EXPECTED_SHA="$(awk -v f="${ZIP_NAME}" '$2 == f {print $1}' "${TMP_DIR}/SHA256SUMS.txt")"
ACTUAL_SHA="$(shasum -a 256 "${TMP_DIR}/${ZIP_NAME}" | awk '{print $1}')"
if [ -n "$EXPECTED_SHA" ] && [ "$EXPECTED_SHA" != "$ACTUAL_SHA" ]; then
  echo "错误：SHA-256 校验不匹配！期望=${EXPECTED_SHA} 实际=${ACTUAL_SHA}" >&2
  exit 1
fi
echo "    SHA-256 校验通过 (${ACTUAL_SHA:0:12}...)"

echo "==> 正在解压并安装至 ${INSTALL_DIR}/${APP_NAME}..."
ditto -xk "${TMP_DIR}/${ZIP_NAME}" "${TMP_DIR}/extracted"

if pgrep -x "PulseBar" >/dev/null 2>&1; then
  osascript -e 'tell application "PulseBar" to quit' >/dev/null 2>&1 || true
  sleep 0.5
  pkill -x "PulseBar" >/dev/null 2>&1 || true
fi

rm -rf "${INSTALL_DIR}/${APP_NAME}"
mv "${TMP_DIR}/extracted/${APP_NAME}" "${INSTALL_DIR}/${APP_NAME}"
xattr -cr "${INSTALL_DIR}/${APP_NAME}" 2>/dev/null || true

echo "==> 启动 PulseBar ${TAG}..."
open "${INSTALL_DIR}/${APP_NAME}"
echo "✅ PulseBar ${TAG} 安装完成（免 Gatekeeper 弹窗）！"
