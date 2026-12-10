#!/usr/bin/env bash
# 重新打包，關掉正在跑的 LiveCaption，再開新版。改完程式碼跑這支就好。
set -euo pipefail
cd "$(dirname "$0")/.."

./tools/build_app.sh release

echo
echo "==> 關閉執行中的 LiveCaption"
pkill -f "LiveCaption.app/Contents/MacOS/LiveCaption" 2>/dev/null || true
# 等舊的真的結束，否則 open 可能只是把舊程序叫到前面。
for _ in $(seq 1 50); do
    pgrep -f "LiveCaption.app/Contents/MacOS/LiveCaption" >/dev/null || break
    sleep 0.1
done

echo "==> 啟動 dist/LiveCaption.app"
open dist/LiveCaption.app
