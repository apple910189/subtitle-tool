#!/usr/bin/env bash
# 把 SwiftPM 執行檔包成 .app bundle。
#
# 為什麼一定要 bundle：ScreenCaptureKit 要「螢幕錄製」權限，而 TCC 是用
# bundle identifier 加簽名來記住授權的。裸執行檔沒有穩定身分，每次跑都會
# 重新問，甚至根本不出現在系統設定的清單裡。
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
BUNDLE_ID="com.samc.livecaption"
APP="dist/LiveCaption.app"

# 版本遞增：原始碼跟上次打包時不一樣，就把 patch 版本號加一。
#
# 版本號只存在 Resources/Info.plist（app 執行時從 bundle 讀出來顯示），
# 所以這裡改的就是唯一的來源。比對原始碼雜湊而不是每次都加，是為了
# 沒改東西重新打包時版本號不會亂跳。排序固定用 LC_ALL=C：不同終端機的
# 語系排出來的檔名順序不同，雜湊就會不同，版本號會白白遞增。
#
# 圖示也算進來：換圖示是使用者看得到的改動，版本號要跟著變，才對得上 app 顯示的版本。
# （Dock 不換新圖示是另一回事，那是 Dock 自己的快取，由 tools/update.sh 處理。）
PLIST="Resources/Info.plist"
HASH_FILE=".build/.version-source-hash"
SOURCE_HASH="$(find Sources Package.swift Resources/AppIcon.icns -type f -print0 | LC_ALL=C sort -z \
    | xargs -0 shasum | shasum | cut -d' ' -f1)"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST")"
if [ "$(cat "$HASH_FILE" 2>/dev/null || true)" != "$SOURCE_HASH" ]; then
    IFS=. read -r MAJOR MINOR PATCH <<< "$VERSION"
    VERSION="$MAJOR.$MINOR.$((PATCH + 1))"
    BUILD="$((BUILD + 1))"
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$PLIST"
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD" "$PLIST"
    mkdir -p .build
    echo "$SOURCE_HASH" > "$HASH_FILE"
    echo "==> 原始碼有變動，版本遞增為 $VERSION (build $BUILD)"
else
    echo "==> 原始碼沒變，沿用版本 $VERSION (build $BUILD)"
fi

echo "==> swift build -c $CONFIG"
swift build -c "$CONFIG"
BIN="$(swift build -c "$CONFIG" --show-bin-path)/LiveCaption"
[ -x "$BIN" ] || { echo "找不到執行檔：$BIN" >&2; exit 1; }

echo "==> 組 bundle"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/LiveCaption"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# 圖示由 tools/make_icon.swift 產生；Info.plist 的 CFBundleIconFile 指向它。
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# 簽名身分決定 TCC 會不會記住你的授權。
#
# ad-hoc 簽名 (`-`) 每次重建 cdhash 都會變，macOS 當成不同的程式，
# 「螢幕錄製」就要重新授權一次。有 Apple Development 憑證的話，
# 簽出來帶 team identifier，身分跨重建穩定，授權一次就好。
IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
    | grep "Apple Development" | head -1 \
    | sed -E 's/.*\) ([0-9A-F]{40}) ".*/\1/' || true)"
# ↑ `|| true` 不能拿掉：沒有憑證時 grep 回傳 1，在 pipefail + set -e 底下
#   整支腳本會無聲退出，根本走不到下面的 ad-hoc 退路。

if [ -n "$IDENTITY" ]; then
    echo "==> 用 Apple Development 憑證簽名 ($IDENTITY)"
    codesign --force --sign "$IDENTITY" --identifier "$BUNDLE_ID" --timestamp=none "$APP"
else
    echo "==> 沒有開發者憑證，退回 ad-hoc 簽名（每次重建都要重新授權螢幕錄製）"
    codesign --force --sign - --identifier "$BUNDLE_ID" --timestamp=none "$APP"
fi
codesign --verify --verbose=1 "$APP"

echo
# 讓 install.sh 知道實際用了哪種簽名，才能給出正確的權限說明。
echo "$IDENTITY" > .build/.signing-identity

echo "完成：$APP"
echo "執行：open $APP"
