<p align="center">
  <img src="docs/images/icon.png" width="128" alt="GrindIsland 圖示">
</p>

<h1 align="center">GrindIsland</h1>

<p align="center">
  把 MacBook 的瀏海變成動態島：播放音樂時顯示同步歌詞，<br>
  調整音量、接上電源或連上耳機時在瀏海旁提示，展開後還有常用工具。
</p>

<p align="center">
  <a href="https://github.com/liaw-boy/GrindIsland/releases/latest"><b>下載最新版</b></a> ·
  <a href="#安裝">安裝</a> ·
  <a href="#功能">功能</a> ·
  <a href="#更新與回到舊版">更新與回到舊版</a> ·
  <a href="#隱私">隱私</a> ·
  <a href="README.en.md">English</a>
</p>

<p align="center">
  <img src="docs/images/lyrics.png" width="640" alt="展開後的歌詞頁：左邊是封面與播放控制，右邊是同步歌詞與翻譯"><br>
  <sub>展開後的歌詞頁。圖中的歌曲、封面與歌詞都是虛構的範例。</sub>
</p>

需求：macOS 14 以上、Apple 晶片（M 系列）。沒有瀏海的螢幕也能用。介面有繁體中文與英文。

## 安裝

1. 到 [Releases](https://github.com/liaw-boy/GrindIsland/releases/latest) 下載 `GrindIsland-<版本>.zip`，解壓縮後把 `GrindIsland.app` 拖進「應用程式」。
2. 第一次開啟會被 macOS 擋下，因為這個 App 沒有經過 Apple 公證：
   - **macOS 15 以上**：先按「完成」，再到「系統設定 › 隱私權與安全性」最下方按「仍要打開」。
   - **macOS 14**：在 App 上按右鍵 ›「打開」，再按一次「打開」。

## 怎麼用

- 把滑鼠停在瀏海上或點一下，島就會展開。停留展開可以在設定關閉。
- 展開後有七個分頁：歌詞、計時、控制、額度、行事曆、暫存、系統。`⌥1` 到 `⌥7` 切換分頁，`Esc` 收起。
- 把檔案拖到瀏海上，會直接打開暫存區。
- 不需要的分頁與提示，到設定裡關閉。

## 功能

每一項都可以在設定裡關閉。

| 功能 | 說明 |
|---|---|
| **同步歌詞** | 支援 Apple Music 與 Spotify，可顯示翻譯，也能控制播放 |
| **Mac 提示** | 音量、亮度、充電與低電量、耳機連線、網路斷線、麥克風與相機使用中 |
| **計時** | 專注計時、倒數（最長 24 小時）與計時器（碼錶），可以同時進行，在島上顯示時間 |
| **行事曆與提醒事項** | 查看當天行程，會議快開始時提示 |
| **暫存區** | 把檔案拖到島上暫放，也能查看最近的截圖與剪貼簿 |
| **截圖與錄影** | 截圖、擷取圖片中的文字、螢幕錄影 |
| **系統資訊** | CPU、記憶體、網路與電量 |
| **AI 額度** | 顯示 AI 工具的剩餘額度，需另外安裝 [UsageView](https://github.com/liaw-boy/UsageView) |

## 權限

用到某個功能時，macOS 才會詢問對應的權限；不允許的話，只有那個功能不能用。

| 權限 | 用途 |
|---|---|
| 控制「音樂」或 Spotify | 讀取正在播放的歌曲、控制播放 |
| 行事曆、提醒事項 | 顯示行程與待辦 |
| 螢幕與系統錄音、麥克風 | 螢幕錄影 |
| 輔助使用 | 由島取代系統的音量與亮度提示 |

## 隱私

App 自己會連網的只有前三項；第四項要你按下才會傳。其他資料都留在你的 Mac。

- **歌詞查詢**：把歌名與歌手送到網易雲音樂或 LRCLIB。
- **Spotify 封面**：播放 Spotify 時，從 Spotify 的圖片伺服器下載。
- **檢查更新**：每天向 GitHub 查詢一次，可以關閉。
- **Taildrop 傳檔**：裝有 Tailscale 命令列工具時，暫存區才有「Taildrop 傳送到」。選了裝置，檔案就會透過 Tailscale 傳過去。

「設定 › 隱私」會列出存在本機的資料，也能在那裡清除。

## 更新與回到舊版

- **更新**：App 每天檢查一次，也可以到「設定 › 關於 › 檢查更新」。每個更新都會先驗證簽章才安裝。
- **改了什麼**：寫在 [Releases](https://github.com/liaw-boy/GrindIsland/releases) 每一版的說明。
- **回到舊版**：結束 App，到 Releases 選舊版本，下載 `GrindIsland-<版本>.zip`，取代「應用程式」裡的 App。想留在舊版，到設定關閉自動檢查更新。

## 已知限制

- 音樂只支援 Apple Music 與 Spotify。
- 歌詞來自網路上的歌詞庫，找不到的歌不會顯示；對不準時可以逐首調整時間差。
- 錄影時錄麥克風需要 macOS 15 以上。
- AI 額度需要 UsageView 提供資料，沒有安裝就沒有內容。
- 錄影超過 5 分鐘時的音畫同步還沒有測試過。

## 開發

```sh
swift test                 # 單元測試
scripts/build-app.sh       # 產生 GrindIsland.app
```

問題與建議請到 [Issues](https://github.com/liaw-boy/GrindIsland/issues)。

## 授權

[MIT](LICENSE)
