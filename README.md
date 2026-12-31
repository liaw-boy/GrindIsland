# GrindIsland

把 MacBook 的瀏海變成動態島：播放音樂時顯示同步歌詞，調整音量、接上電源或連上耳機時在瀏海旁提示，展開後還有常用工具。沒有瀏海的螢幕也能用。

*A dynamic island for the MacBook notch: synced lyrics, Mac notices and handy tools. [English](#english)*

需求：macOS 14 以上、Apple 晶片。介面有繁體中文與英文。

## 安裝

1. 到 [Releases](https://github.com/liaw-boy/GrindIsland/releases/latest) 下載 `GrindIsland-<版本>.zip`，解壓縮後把 `GrindIsland.app` 拖進「應用程式」。
2. 第一次開啟會被 macOS 擋下，因為這個 App 沒有經過 Apple 公證：
   - **macOS 15 以上**：先按「完成」，再到「系統設定 › 隱私權與安全性」最下方按「仍要打開」。
   - **macOS 14**：在 App 上按右鍵 ›「打開」，再按一次「打開」。

之後的新版本可以在 App 內更新：「設定 › 關於 › 檢查更新」。每個更新都會先驗證簽章才安裝。

## 功能

每一項都可以在設定裡關閉。

| 功能 | 說明 |
|---|---|
| **同步歌詞** | 支援 Apple Music 與 Spotify，可顯示翻譯，也能控制播放 |
| **Mac 提示** | 音量、亮度、充電與低電量、耳機連線、網路斷線、麥克風與相機使用中 |
| **計時** | 專注計時、倒數（可取名存成常用）與計時器（碼錶），在島上顯示時間 |
| **行事曆與提醒事項** | 查看當天行程，可新增、修改與刪除；會議快開始時提示 |
| **暫存區** | 把檔案拖到島上暫放，也能查看最近的截圖與剪貼簿 |
| **截圖與錄影** | 截圖、擷取圖片中的文字、螢幕錄影 |
| **系統資訊** | CPU、記憶體、網路與電量 |
| **AI 額度** | 顯示 AI 工具的剩餘額度，需另外安裝 [UsageView](https://github.com/liaw-boy/UsageView) |

## 權限

用到某個功能時，macOS 才會詢問對應的權限；不允許的話，只有那個功能不能用。

| 權限 | 用途 |
|---|---|
| 控制「音樂」或 Spotify | 讀取正在播放的歌曲、控制播放 |
| 行事曆、提醒事項 | 顯示行程與待辦；新增、修改與刪除行程，將待辦標示為完成 |
| 螢幕與系統錄音、麥克風 | 螢幕錄影 |
| 輔助使用 | 由島取代系統的音量與亮度提示 |

## 隱私

會連網的只有三處，其他資料都留在你的 Mac：

- **歌詞查詢**：把歌名與歌手送到網易雲音樂或 LRCLIB。
- **Spotify 封面**：播放 Spotify 時，從 Spotify 的圖片伺服器下載。
- **檢查更新**：每天向 GitHub 查詢一次，可以關閉。

「設定 › 隱私」會列出存在本機的資料，也能在那裡清除。

## 開發

```sh
swift test                 # 單元測試
scripts/build-app.sh       # 產生 GrindIsland.app
```

問題與建議請到 [Issues](https://github.com/liaw-boy/GrindIsland/issues)。

## 授權

[MIT](LICENSE)

---

## English

GrindIsland turns the MacBook notch into a dynamic island: synced lyrics for Apple Music and Spotify, Mac notices (volume, brightness, charging, headphones), and pages for a focus timer, calendar and reminders, a file shelf, screenshots, screen recording and system stats. Every feature can be turned off. Requires macOS 14 or later on Apple silicon; the interface is available in English.

**Install:** download `GrindIsland-<version>.zip` from [Releases](https://github.com/liaw-boy/GrindIsland/releases/latest), unzip it and move the app to Applications. It is not notarized by Apple, so macOS blocks the first launch. On macOS 15 or later, open **System Settings › Privacy & Security** and click **Open Anyway**; on macOS 14, right-click the app and choose **Open**. Later updates are installed from inside the app after their signature is verified.

**Privacy:** the app goes online only for lyric lookups (title and artist, to NetEase Cloud Music or LRCLIB), Spotify cover images, and a daily update check on GitHub that you can turn off.
