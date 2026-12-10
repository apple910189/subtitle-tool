#!/usr/bin/env bash
# 建置並安裝到 /Applications，之後從 Spotlight 或 Launchpad 就能開。
#
# 裝到 /Applications 不只是為了方便：macOS 的「登入時自動啟動」(SMAppService)
# 要求 app 位在這裡，放在別處註冊會失敗。
set -euo pipefail
cd "$(dirname "$0")/.."

DEST="/Applications/LiveCaption.app"

./tools/build_app.sh release
IDENTITY_USED="$(cat .build/.signing-identity 2>/dev/null || true)"

echo
echo "==> 安裝到 $DEST"
# 執行中的舊版本要先關掉，不然覆蓋會失敗。
pkill -f "LiveCaption.app/Contents/MacOS/LiveCaption" 2>/dev/null || true
sleep 1
rm -rf "$DEST"
cp -R dist/LiveCaption.app "$DEST"

echo
echo "完成。接下來："
echo "  1. 用 Spotlight（⌘空白）搜尋「LiveCaption」開啟，或：open -a LiveCaption"
echo "  2. 它會出現在 Dock，選單列也有圖示"
echo "  3. 要開機自動啟動：控制列齒輪 → 設定 →「登入時自動啟動」"

if [ -n "$IDENTITY_USED" ]; then
    echo
    echo "（用開發者憑證簽名，身分跨重建穩定，不需要重新授權螢幕錄製。）"
else
    echo
    echo "注意：ad-hoc 簽名每次重建身分都會變，「螢幕錄製」權限要重新授權。"
    echo "      舊記錄先清掉才會重新詢問："
    echo "      tccutil reset ScreenCapture com.samc.livecaption"
fi
