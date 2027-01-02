<p align="center">
  <img src="docs/images/app-icon.png" width="112" alt="UsageView 圖示">
</p>

<h1 align="center">UsageView</h1>

<p align="center">
  在 macOS 狀態列看 Claude、Codex、Antigravity、OpenCode 還剩多少額度。<br>
  查詢額度不會消耗任何 token 或對話次數。
</p>

<p align="center">
  <a href="https://github.com/liaw-boy/UsageView/releases/latest/download/UsageView.dmg"><b>下載 UsageView.dmg</b></a> ·
  <a href="#-安裝">安裝步驟</a> ·
  <a href="#-功能">功能</a> ·
  <a href="#更新與回到舊版">更新與回到舊版</a> ·
  <a href="#-唯讀與安全">隱私與安全</a> ·
  <a href="README.en.md">English</a>
</p>

<p align="center">
  <img src="docs/images/menubar-modes.png" width="620" alt="狀態列的四種樣子：品牌圖示加兩行百分比、單行百分比、進度圓環，以及快重置或快用完時的顏色">
</p>

<table align="center">
  <tr>
    <td align="center" valign="top" width="50%">
      <img src="docs/images/dashboard-preview.png" width="380" alt="主面板：每家服務一張卡片，有雙環儀表、5 小時與 7 天進度條、配速提示和花費"><br>
      <sub>主面板</sub>
    </td>
    <td align="center" valign="top" width="50%">
      <img src="docs/images/settings-preview.png" width="380" alt="偏好設定：選擇每家服務要顯示在面板、狀態列或懸浮球，以及顯示方式"><br>
      <sub>偏好設定（上半部）</sub>
    </td>
  </tr>
</table>

<p align="center"><sub>畫面中的方案與數字都是虛構的範例。</sub></p>

UsageView 常駐在狀態列，也可以改用桌面懸浮球。它以唯讀方式查詢各家 AI 訂閱的 5 小時與 7 天額度，並離線統計本機的 token 用量與換算成 API 的花費。

## <img src="docs/icons/download.svg" width="20" height="20" align="top" alt=""> 安裝

需要 macOS 14 以上、Apple 晶片（M 系列）的 Mac，並已登入至少一家支援的服務。

1. 下載最新版 **[`UsageView.dmg`](https://github.com/liaw-boy/UsageView/releases/latest/download/UsageView.dmg)**，打開後把 `UsageView.app` 拖進「應用程式」資料夾。
2. 第一次開啟會被 macOS 擋下，因為這個 App 沒有經過 Apple 公證：
   - **macOS 15 以上**：先按「完成」，再到「系統設定 › 隱私權與安全性」最下方按「仍要打開」。
   - **macOS 14**：在 App 上按右鍵 ›「打開」，再按一次「打開」。

   也可以在終端機移除下載隔離標記。這會跳過 macOS 對這個 App 的第一次檢查，請只用在從本專案 Releases 下載的檔案：
   ```bash
   xattr -dr com.apple.quarantine /Applications/UsageView.app
   ```
3. 圖示會出現在狀態列，按一下就能打開面板。UsageView 沒有 Dock 圖示。

### 狀態列的顏色

- **平常**：白色顯示 `5H` 與 `7D` 百分比。
- **距離重置不到 1 小時**：該列轉為服務的品牌色（Claude 橘、Codex 綠、Antigravity 藍），提醒趁重置前用完。
- **額度快用完**：已用 `80%` 轉為琥珀黃，`95%` 轉為紅色。

## <img src="docs/icons/gauge.svg" width="20" height="20" align="top" alt=""> 支援的服務

| 服務 | 額度來源 | 本機統計 |
| :--- | :--- | :--- |
| **Claude** | Claude Code 登入（唯讀）；也可從 Claude Code 狀態列即時讀取，減少 API 查詢 | `~/.claude/projects` |
| **Codex** | `~/.codex/auth.json`（唯讀） | `~/.codex/sessions` |
| **Antigravity** | `agy` 的登入（Keychain，唯讀），自動支援 Antigravity App 與 IDE | `~/.gemini/antigravity*` |
| **OpenCode** | 沒有額度 API，只讀本機 `opencode.db`；可選 Go / Go Plus / 自訂預算換算百分比（估算） | 同左 |

每家服務都有三個獨立開關：**追蹤**、**面板**、**狀態列**（開啟懸浮球後另有**懸浮球**）。未追蹤的服務完全不讀憑證、不發請求。

## <img src="docs/icons/sparkles.svg" width="20" height="20" align="top" alt=""> 功能

### 狀態列與桌面懸浮球

| 設定 | 選項 | 說明 |
| :--- | :--- | :--- |
| **模式** | `全部` / `單一` / `輪播` | 並排顯示多家、固定一家，或定時輪播 |
| **週期** | `僅 5 小時` / `5 小時 + 7 天` | 單行百分比，或上下兩行 |
| **圖示** | `品牌圖示` / `進度圓環` | 各家官方圖示，或高對比圓環 |
| **百分比** | `剩餘 %` / `已用 %` | 進度條、時間刻度與雙環同步切換 |

- 狀態列與懸浮球**各有一套獨立設定**，也可只開其中一個（至少保留一個，因為 App 沒有 Dock 圖示）。
- **桌面懸浮球**：圓球或膠囊外觀，置頂於所有視窗與全螢幕上方，可拖曳並記住位置，左鍵開面板、右鍵快捷選單；滑鼠移入時變為不透明，不會超出螢幕範圍。
- **貼右邊自動隱藏**：懸浮球改成螢幕右邊的一個把手，滑鼠移過去滑出完整面板，離開後收回（預設關閉）。
- **全域快捷鍵**：在設定錄一組按鍵，就能在任何程式中開關面板（預設不設定，不需要「輔助使用」權限）。
- 狀態列以隱藏的 `100%` 等寬模板鎖定寬度，輪播切換時不跳動、不截斷。

### 主面板

- **方案標籤與額外額度**：Claude `Max 5x` / `Max 20x` / `Pro`、Codex `Plus` / `Pro`、Antigravity `Ultra` / `Pro`，以及 Claude Extra Usage、Codex Credits。
- **時間刻度與預估**：進度條上的白色刻度標示週期已過的比例，並依消耗速度預估「重置前剩約 XX%」或「約 X 小時後用完」。
- **雙環儀表**：外環 5 小時、內環 7 天；Antigravity 分開顯示 Gemini 與 Claude/GPT 兩個額度池。
- **配速提示**：把 5 小時與 7 天額度的剩餘時間與用量合起來評估，給出「快一點用」「放心用」「少用一點」「省著點用」「要沒了」五段建議。其中一個用得太快、另一個還寬裕時，提醒會緩和成「少用一點」；任一個用到 82% 以上就由較緊的決定。
- **本機花費**：離線掃描本機紀錄，顯示今日與近 30 天的 token 數和 API 等效美金。
- **分享**：卡片可透過 macOS 分享選單送出圖卡，同時複製到剪貼簿。

### <img src="docs/icons/app-window.svg" width="18" height="18" align="top" alt=""> 主視窗

| 頁面 | 內容 |
| :--- | :--- |
| **設定** | 服務開關、狀態列與懸浮球顯示、更新頻率、通知、開機啟動、版本更新 |
| **用量統計** | 總覽、各家對比、時段熱圖、依專案統計、額度歷史（保留 30 天） |
| **對話管理** | 瀏覽與預覽 Claude / Codex / Antigravity 對話、匯出 Markdown、一鍵移到垃圾桶釋放空間 |
| **工具管理** | 檢視 OpenCode / Claude Code / Codex 的 skill、MCP、plugin、agent，可停用或移除（檔案一律移到垃圾桶） |

### 通知與更新頻率

- 用量超過 `80%` / `95%`，或照目前速度會明顯早於重置時間用完時提醒（同一窗口各提醒一次）；額度重置回滿時通知。
- 可另外開啟「每週額度快過期提醒」：7D 額度剩一半以上、24 小時內就要重置時提醒一次（預設關閉）。
- Claude 或 OpenAI 官方狀態頁回報異常時，對應卡片會直接標示（每 5 分鐘檢查，可在設定關閉）。
- 動畫會遵守 macOS 的「減少動態效果」設定。
- 背景更新頻率可選 `2m` / `5m` / `10m` / `15m` / `30m`，以磁碟上的最後更新時間排程，重啟 App 或打開面板不會多打 API。
- **被官方限流（HTTP 429）時**：照伺服器要求的時間等待（上限 6 小時），沒有指定則等 5 分鐘再自動重試；期間顯示上次的資料，手動重新整理隨時可用。
- 沒有訂閱額度或登入權限不足的帳號，會直接顯示原因，不會反覆重試。
- Claude 登入憑證過期時會直接提示「Token 已過期」，不會送出請求；按卡片上的「更新登入」會開啟終端機執行 `claude`，換新後會自動恢復。
- 主要使用桌面版 Claude 時，可在設定開啟「登入過期時改用桌面版 Claude 的登入」（預設關閉）：終端機版登入失效時改讀桌面版的登入，只讀取、不修改，且必須是同一個帳號。macOS 詢問鑰匙圈授權時請選「永遠允許」，更新 App 後可能要關閉再開啟一次。不再使用時，除了關閉開關，也可在「鑰匙圈存取」的 `Claude Safe Storage` 移除 UsageView 的權限。

### 命令列

```bash
/Applications/UsageView.app/Contents/MacOS/UsageView status          # 目前額度
/Applications/UsageView.app/Contents/MacOS/UsageView status --json   # 給腳本、tmux 或其他狀態列工具使用
```

只讀取 App 上次儲存的資料，不連網、不讀憑證，可以頻繁執行；要有最新數字，App 需在執行中。`isOutdated` 為 `true` 代表該窗口已重置、App 還沒更新。沒有資料的欄位（`plan`、`resetsAt`、`spend`、`todayUSD`）會省略。

## <img src="docs/icons/shield-check.svg" width="20" height="20" align="top" alt=""> 唯讀與安全

查詢額度、服務狀態與新版本的請求都必須通過 [`EndpointGuard`](Sources/QuotaBarCore/Services/EndpointGuard.swift) 白名單（只允許 HTTPS、固定的 method + host + path、不允許 query string，也不跟隨轉址）：

| 用途 | 允許的端點 |
| :--- | :--- |
| **Claude 額度** | `GET api.anthropic.com/api/oauth/usage` |
| **Codex 額度** | `GET chatgpt.com/backend-api/wham/usage` |
| **Antigravity 額度與方案** | `POST [daily-]cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary`、`:loadCodeAssist` |
| **Antigravity token 續期** | `POST oauth2.googleapis.com/token` |
| **檢查更新** | `GET api.github.com/repos/liaw-boy/UsageView/releases/latest` |
| **官方服務狀態**（不帶憑證） | `GET status.claude.com/api/v2/components.json`、`status.openai.com/api/v2/components.json` |

- 不呼叫任何推論、重設額度或扣點的端點，也不輪換 Claude / Codex 的 OAuth refresh token。
- 原始碼不內嵌任何 API Key、OAuth Client Secret 或個人路徑；憑證只在執行時唯讀載入，access token 只存在記憶體。
- 下載更新時從 `github.com` 的 Releases 取得檔案；電腦上裝有 GitHub CLI（`gh`）時，檢查與下載會改用它。只接受以內嵌公鑰驗證通過的 Ed25519 簽章。
- 不修改各家的登入資料。其他程式的設定只在下面兩種情況會改：
  - **讀取額度**：開啟「從 Claude Code 狀態列讀取額度」時，會改 Claude Code 的 `~/.claude/settings.json`。改之前先備份，原本的狀態列照常顯示，關閉後還原。
  - **工具管理**：依你按下的操作，新增、移除、停用、重新啟用或授權 Claude Code 與 OpenCode 的 MCP 和 plugin，會改到它們的設定。大多是執行 `claude` 或 `opencode` 的指令；移除 OpenCode 的 MCP 是直接改它的設定檔，改之前先備份。
- 對話管理與工具管理也會動到檔案（例如新增或移除 skill），同樣只在你操作時執行；移除的檔案與資料夾都進垃圾桶。

## 更新與回到舊版

App 啟動時與之後每 6 小時檢查一次新版本，也可以在設定按「檢查更新」。找到新版時由你按下更新，App 才會下載、驗證簽章、替換並重新開啟。每一版改了什麼寫在 [Releases](https://github.com/liaw-boy/UsageView/releases)。

想回到舊版：

1. 按面板右下角的「結束」。
2. 到 [Releases](https://github.com/liaw-boy/UsageView/releases) 選舊版本，下載那一版的 `UsageView.dmg`，拖進「應用程式」並選「取代」。
3. 照[安裝](#-安裝)的步驟再允許開啟一次。

舊版會繼續提示有新版本，不按更新就會留在舊版。

## 已知限制

- 沒有經過 Apple 公證，第一次開啟要手動允許；下載檔只支援 Apple 晶片。
- 額度來自各家服務自己的介面，不是公開承諾的 API，對方改動時可能暫時讀不到。
- OpenCode 沒有額度 API，百分比是依你設定的預算估算；所有花費都是依 API 價格換算的估計，不是帳單。

## <img src="docs/icons/terminal.svg" width="20" height="20" align="top" alt=""> 從原始碼建置與測試

需要 **macOS 14 (Sonoma)** 以上與 **Swift 5.10+**（Xcode Command Line Tools）。

```bash
swift test                    # 單元測試
QUOTABAR_LOG=1 swift run      # 開發模式，印出所有通過白名單的請求
./bundle.sh                   # 打包 UsageView.app / .zip / .dmg（含圖示生成）
open UsageView.app
```

## <img src="docs/icons/folder-tree.svg" width="20" height="20" align="top" alt=""> 專案結構

```text
usage-statusbar/
├── Package.swift                 # SwiftPM（package 名稱 QuotaBar，產出 UsageView.app）
├── bundle.sh                     # Release 打包、圖示生成、ad-hoc codesign
├── scripts/                      # 發版、更新簽章、圖示繪製腳本
├── docs/                         # README 圖片、圖示與更新規則紀錄
├── Sources/
│   ├── QuotaBarCore/             # 資料層（無 UI）
│   │   ├── Models/               # MetricLine、ProviderSnapshot、配速模型
│   │   ├── Providers/            # Claude / Codex / Antigravity / OpenCode
│   │   ├── Services/             # EndpointGuard、HTTPClient、憑證、本機掃描、對話與工具管理、自動更新
│   │   └── Stores/               # 設定、快取與更新排程、額度歷史
│   └── QuotaBar/                 # App（AppKit + SwiftUI）
│       ├── App/                  # 進入點、狀態列、懸浮球、主視窗、工具管理視窗
│       └── Views/                # 主面板、儀表、用量統計、對話管理
└── Tests/QuotaBarTests/          # 單元測試（只依賴 QuotaBarCore）
```

## 授權

目前沒有附上授權條款，作者尚未選定。介面圖示來自 [Lucide](https://lucide.dev)（ISC 授權，見 [`docs/icons/LICENSE-lucide.txt`](docs/icons/LICENSE-lucide.txt)）。
