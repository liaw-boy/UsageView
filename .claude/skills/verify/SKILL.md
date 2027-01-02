---
name: verify
description: 提交前、發版前或回報完成前，確認 UsageView 的改動真的能用：跑對應測試，用虛構資料執行剛建置的程式，打開輸出的畫面看，並試著弄壞它。只改文件時跳過。
---

# 驗證 UsageView

指令都在專案根目錄執行。任何一步失敗：找出原因、修好、從步驟 1 重來。不放寬測試，不重跑到過為止。

## 不能做

- 不直接啟動 App：不跑 `swift run`、不開 `.app`、不執行沒帶參數的 `.build/debug/QuotaBar`。它一啟動就讀憑證、連網，還會改使用者的 `~/.claude/settings.json`；改 `HOME` 擋不住，偏好設定照樣讀寫真的那份。
- 不在沙盒外執行 `--export-docs-images`（每次會在使用者的偏好設定資料夾留下數個檔案）或 `status`（會讀真實用量）。一律用步驟 2 的腳本。
- 不關使用者正在用的 UsageView。

## 每次提交前

### 1. 建置與對應測試（平常約 1 分鐘；全新資料夾第一次約 5–6 分鐘）

```sh
/usr/sbin/taskpolicy -c background nice -n 15 timeout 900 swift build
```

```sh
/usr/sbin/taskpolicy -c background nice -n 15 timeout 900 swift test --filter 'JSONCTextTests|Tooling'
```

`--filter` 換成改到的那一列，這些就是「弄壞它」的測試。名稱打錯也會顯示成功，所以要看到 `Executed N tests` 的 N 大於 0。

| 改到 | `--filter` |
|---|---|
| 各家回應解析、登入狀態 | `OddResponseTests\|QuotaBarTests/\|ClaudeAvailabilityTests\|AntigravityRuntimeTests\|ClaudeDesktopLoginTests` |
| 網路請求、白名單 | `testAllowlist\|HTTPTransportTests\|testOpenCodeAddsNoNetworkEndpoints` |
| JSONC 設定檔、工具管理 | `JSONCTextTests\|Tooling` |
| 快取、掃描、歷史、`status` | `LocalScanTests\|UsageStatisticsTests\|OpenCodeUsageTests\|StatusCommandTests` |
| 更新頻率、限流、離線 | `RetryBackoffTests\|RefreshIntervalTests\|ExpiredLoginTests\|NetworkRecoveryTests\|StaleErrorVisibilityTests\|QuotaBarTests/` |
| 對話管理與清理 | `ConversationCleanupTests\|ClaudeSessionScanTests` |
| 狀態列橋接、自動更新 | `ClaudeStatusLine\|UpdateSecurityTests\|PendingUpdateTests\|UpdateHardeningTests` |

`ConversationCleanupTests` 會把虛構檔案短暫放進垃圾桶再清掉；中途被中斷才會留下。

表格裡的 `\|` 貼到指令時改成 `|`。沒列到的改動，找 `Tests/QuotaBarTests/` 裡同名的測試；沒有就補一個，修 bug 時要先看它在修正前失敗。

### 2. 用虛構資料實際執行（約 15 秒，含重新建置）

```sh
.claude/skills/verify/offline-check.sh
```

它先重新建置，再於沙盒裡執行（擋網路、鑰匙圈、真實設定與家目錄寫入），試 `status` 正常、連跑兩次、沒有快取、快取寫到一半、參數打錯，並匯出兩次畫面。最後一行要是 `PASS`。

接著真的打開它列出的第一輪三張 PNG（面板、設定頁、狀態列），和 `docs/images/` 的同名圖比：文字有沒有被切掉、重疊、缺圖示，改到的地方是否如預期。開發版的版本號顯示 v0.3.0、`docs/images/` 的設定頁圖只有上半段，都是正常的。

## 發版前

先完成上面兩步，再跑全套測試（約 1 分鐘）：

```sh
/usr/sbin/taskpolicy -c background nice -n 15 timeout 900 swift test
```

打包一定在暫存的 clone 裡做：`bundle.sh` 會先刪掉同資料夾的 `UsageView.app`，使用者可能正從那裡執行。clone 只含已提交的內容。約 5 分鐘。

```sh
T=$(mktemp -d) && git clone -q . "$T/repo" && (cd "$T/repo" && /usr/sbin/taskpolicy -c background nice -n 15 timeout 900 env -u UPDATE_SIGNING_KEY ./bundle.sh) && codesign --verify --strict "$T/repo/UsageView.app" && "$T/repo/UsageView.app/Contents/MacOS/UsageView" --version && echo "BUNDLE OK $T"
```

要看到版本號等於 `bundle.sh` 裡的版本，且最後有 `BUNDLE OK`。沒有簽章私鑰的警告是正常的；正式簽章與發佈走 `scripts/release.sh`。

## 回報

- 寫明跑了哪些指令、測試數、看了哪幾張圖、看到什麼。
- 這些沒有自動檢查，改到就明講「畫面未驗證」，請使用者在正式版確認：主視窗、統計、對話管理、工具管理、懸浮球、淺色模式、動畫、滑鼠點擊、通知、真實帳號的額度。
