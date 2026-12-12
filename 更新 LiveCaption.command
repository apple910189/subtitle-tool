#!/usr/bin/env bash
# 在 Finder 點兩下就能更新：打包最新版、裝到 /Applications、清掉 Dock 舊圖示、開新版。
#
# 實際工作都在 tools/update.sh；這裡只是讓 Finder 能直接執行的入口。
# Terminal 執行 .command 時工作目錄是家目錄，所以要先切到這個檔案所在的專案目錄。
cd "$(dirname "$0")" || exit 1

if ./tools/update.sh; then
    echo
    echo "✅ 更新完成，這個視窗可以關掉了。"
    exit 0
else
    echo
    echo "❌ 更新失敗，錯誤訊息在上面。按 Return 關閉。"
    read -r _
    exit 1
fi
