#!/usr/bin/env bash
# 一鍵更新：打包最新版、裝到 /Applications、清掉 Dock 上的舊圖示，再打開新版。
#
# 為什麼要清 Dock：dist/ 裡也有一份同 bundle id 的 LiveCaption.app。之前從 dist
# 開過或釘選過的話，Dock 會留著指向那份（或其他舊路徑）的圖示，點下去開到的是
# 舊版，或 Dock 上同時出現兩個 LiveCaption。指向 /Applications 的釘選會保留——
# 它本來就會開到剛裝好的新版。
set -euo pipefail
cd "$(dirname "$0")/.."

DEST="/Applications/LiveCaption.app"
PROC="LiveCaption.app/Contents/MacOS/LiveCaption"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

# install.sh 會打包（版本自動遞增）、關掉舊版、複製到 /Applications。
./tools/install.sh

# install.sh 只 sleep 1 秒；這裡確認舊程序真的結束，否則 open 只會把舊的叫到前面。
for _ in $(seq 1 50); do
    pgrep -f "$PROC" >/dev/null || break
    sleep 0.1
done
if pgrep -f "$PROC" >/dev/null; then
    echo "==> 舊版沒有自己結束，強制關閉"
    pkill -9 -f "$PROC" 2>/dev/null || true
fi

echo
echo "==> 讓系統以 /Applications 那份為準"
# 註銷 dist/ 那份，Spotlight、open -a、Dock 才不會挑到它。
[ -d dist/LiveCaption.app ] && "$LSREGISTER" -u "$PWD/dist/LiveCaption.app" 2>/dev/null || true
"$LSREGISTER" -f "$DEST"

echo "==> 清理 Dock 上的舊 LiveCaption 圖示"
# 透過 defaults export/import 改，而不是直接改 plist 檔：Dock 的設定有 cfprefsd
# 快取，直接改檔案常常被快取蓋回去。
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
defaults export com.apple.dock "$TMP/dock.plist"
REMOVED="$(python3 -I - "$TMP/dock.plist" "$DEST" <<'PY'
import plistlib, sys
from urllib.parse import unquote, urlparse

path, dest = sys.argv[1], sys.argv[2].rstrip("/")
with open(path, "rb") as f:
    dock = plistlib.load(f)

def app_path(item):
    data = item.get("tile-data", {})
    url = data.get("file-data", {}).get("_CFURLString", "")
    return unquote(urlparse(url).path).rstrip("/"), data.get("bundle-identifier", "")

removed = []
for section in ("persistent-apps", "recent-apps"):
    kept = []
    for item in dock.get(section, []):
        p, bid = app_path(item)
        is_ours = bid == "com.samc.livecaption" or p.endswith("/LiveCaption.app")
        # 只留指向 /Applications 的那個；其他路徑（dist/、.build/、舊位置）都是舊圖示。
        if is_ours and p != dest:
            removed.append(f"{section}: {p or '(無路徑)'}")
        else:
            kept.append(item)
    if section in dock:
        dock[section] = kept

if removed:
    with open(path, "wb") as f:
        plistlib.dump(dock, f, fmt=plistlib.FMT_BINARY)
print("\n".join(removed))
PY
)"
if [ -n "$REMOVED" ]; then
    echo "$REMOVED" | sed 's/^/    移除 /'
    defaults import com.apple.dock "$TMP/dock.plist"
    # Dock 要重啟才會讀新設定；只有真的改了才重啟，免得每次更新 Dock 都閃一下。
    killall Dock
else
    echo "    沒有舊圖示"
fi

echo "==> 開啟 $DEST"
open "$DEST"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$DEST/Contents/Info.plist")"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$DEST/Contents/Info.plist")"
echo
echo "完成：已安裝並開啟 v$VERSION (build $BUILD)"
