---
name: verify
description: 提交前、發版前或回報完成前，確認 GrindIsland 的改動真的能用：用暫存家目錄跑測試、確認打包得起來，試著弄壞它，並說清楚哪些畫面沒驗證。只改文件時跳過。
---

# 驗證 GrindIsland

指令都在專案根目錄執行。任何一步失敗：找出原因、修好、從步驟 1 重來。不放寬測試，不重跑到過為止。

## 不能做

- 不關掉、重啟或覆蓋使用者正在執行的 GrindIsland，也不在專案資料夾跑 `scripts/build-app.sh`（預設會換掉那份 `GrindIsland.app`）。
- 不啟動 `.build/debug/GrindIsland`：它會在使用者的島上再疊一個、搶媒體鍵與快速鍵、控制音樂 App，並清理真實的歌詞快取。`--simulate-*`、`--test-*` 只換掉部分資料，擋不住這些。使用者當次明確同意，才照 `CLAUDE.md` 的參數啟動。
- 不跑 `scripts/release.sh`，它會用鑰匙圈的金鑰。
- 下面指令裡的 `CFFIXED_USER_HOME` 不可拿掉：它讓歌詞快取、額度檔等路徑改到暫存資料夾。它擋不住 UserDefaults，但測試跑在 `xctest` 自己的設定裡，碰不到 App 的。有幾個測試會在 `~/Library/Preferences` 留下隨機名稱的小檔（`shelf-test-*`、`LyricOffsetsTests-*` 等），無害，但不要說「沒有寫入家目錄」。

## 每次提交前

### 1. 建置與測試（平常約 3–4 分鐘，多半花在錄影檔與磁碟滿的測試；全新資料夾第一次約 8 分鐘）

```sh
/usr/sbin/taskpolicy -c background nice -n 15 timeout 900 swift build --build-tests && CFFIXED_USER_HOME="$(mktemp -d)" /usr/sbin/taskpolicy -c background nice -n 15 timeout 900 swift test --skip-build
```

要看到 `Executed N tests` 與 `0 failures`，N 目前是 265。沒接螢幕或關掉錄影功能時有幾項會略過，要在回報寫出來。過程中畫面可能閃過小視窗，是正常的；沒有真的錄影，也不連網。

### 2. 補上這次改動的破壞測試

弄反前先把那個檔 `cp` 到暫存資料夾，還原時複製回來並用 `cmp` 確認相同；不用 `git checkout`、`restore`、`stash` 還原，會丟掉還沒提交的修改。

先確認測試裡有這次的情況，沒有就補一個，只用虛構歌曲與暫存資料夾。把改動暫時弄反，看到步驟 1 失敗，再還原並重跑步驟 1，要通過；弄反後仍通過，就是沒被測到，要補測試：

| 改到 | 一定要有的情況 | 現有測試 |
|---|---|---|
| 歌詞解析、抓取、快取 | 壞掉的時間標記、斷網時重新抓取要留住舊歌詞、檔案過大 | `ParseLRCTests`、`LyricRefetchTests`、`LimitedDownloadTests`、`LyricCacheTests` |
| 錄影、截圖 | 啟動到一半按停止、連按兩次、寫不進資料夾、同名檔已存在 | `RecordingStartTests`、`CaptureStartStopTests`、`ScreenCaptureTests` |
| 暫存區、剪貼簿 | 檔案已不在、同一個檔案放兩次、連按兩次清除後還原 | `ShelfStoreTests`、`ClipboardHistoryTests` |
| 計時、行事曆 | 重開後接續、跨日與夏令時間、只動有改到的欄位 | `TimerClocksTests`、`CalendarEditsTests` |
| 額度頁 | 超出範圍的數字、已過重設時間 | `AIUsageTests`、`AIUsageExtremeTests`、`ClaudeQuotaTests` |
| 任何畫面文字 | 每句中文都有英文 | `LocalizationTests` |

## 發版前

先完成上面的步驟，再於暫存的 clone 裡打包（約 5 分鐘）。clone 只含已提交的內容。前面放一個假的 `security`，讓腳本找不到簽章身分而改用臨時簽章，不會讀鑰匙圈。

```sh
T=$(mktemp -d) && mkdir "$T/bin" && printf '#!/bin/sh\nexit 1\n' > "$T/bin/security" && chmod +x "$T/bin/security" && git clone -q . "$T/repo" && (cd "$T/repo" && /usr/sbin/taskpolicy -c background nice -n 15 timeout 900 env -u SIGN_ID PATH="$T/bin:$PATH" scripts/build-app.sh "$T/GrindIsland.app") && codesign --verify --deep --strict "$T/GrindIsland.app" && codesign -dv "$T/GrindIsland.app" 2>&1 | grep 'Signature=adhoc' && [ "$(plutil -extract CFBundleShortVersionString raw "$T/GrindIsland.app/Contents/Info.plist")" = "$(plutil -extract CFBundleShortVersionString raw Support/Info.plist)" ] && echo "BUNDLE OK $T"
```

要看到 `no "…" identity: ad-hoc signing`、`Signature=adhoc` 與 `BUNDLE OK`（版本號和 `Support/Info.plist` 不同就不會印出來；這次要發的版本號仍要自己看過那個檔）。不要打開它。正式簽章與發佈未驗證。

## 回報

- 寫明跑了哪些指令、`Executed` 的測試數與略過幾項、弄反了哪裡與怎麼失敗。
- 沒有離線輸出畫面的功能，所以一律明講「畫面未驗證」：島的外觀、展開與收合動畫、點擊範圍、多螢幕、各分頁、設定視窗、英文排版，以及真的錄影、控制音樂、行事曆權限、自動更新。外觀有改就請使用者確認後再發版。
