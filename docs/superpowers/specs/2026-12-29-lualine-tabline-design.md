# 以 lualine 重寫 tabline（取代 bufferline.nvim + tabline.nvim）

- 分支：`worktree-lualine-tabline`（worktree：`.claude/worktrees/lualine-tabline`）
- 試用：`NVIM_APPNAME=nvim-lualine-tabline nvim`（外掛目錄與主設定共用，**不要**在試用的 nvim 執行 `:Lazy update/sync/restore`）

## 目標

1. 用 lualine 的 `tabline` 區塊顯示整合後的 tabline：左邊 buffer 列表、右邊分頁。
2. 取代 bufferline.nvim 與 tabline.nvim，但保留退路：bufferline 的外掛設定保留，以 `enabled = true / false`
   切換。`false`（預設）用新的 lualine tabline；`true` 回到原本的 bufferline + tabline.nvim。
3. buffer 修改狀態切換時，tabline 重算成本 < 1 ms（目前約 90 ms，舊版曾達 2 s）。
4. 外觀盡量與現在相同。

## 已確認的範圍

| 類別 | 項目 |
|---|---|
| 顯示 | jumplist 上一步／下一步按鈕；側欄 offset（含 edgy 自動補上）；buffer 圖示、名稱、修改標記、關閉按鈕、目前指示條；`.md` 不顯示副檔名、名稱截斷、同名加上層目錄；診斷數量；分組（含 pill 分隔、收合）；左右截斷標記與數量；右側分頁（數字累加命名、可改名、可點擊）；log buffer 只在最後一個分頁顯示 |
| 操作 | 上一個／下一個；移動位置；跳第 N 個／最後一個；關閉（保留視窗配置）；分組展開收合、關閉整組；釘選；滑鼠（左鍵切換、右鍵垂直分割、關閉按鈕、點分頁）；關閉左／右全部；依目錄、副檔名、相對目錄排序；分頁改名 |
| 不做 | 挑選模式（`BufferLinePick` / `BufferLinePickClose`）：第一版不做 |

## 新舊切換

- 只有一個開關：bufferline 外掛設定的 `enabled`。tabline.nvim 是 bufferline 的 dependency，跟著一起啟用或停用。
- 新模組只在 bufferline 停用時啟動，兩者不會同時運作。
- 新模組提供與 bufferline 同名的指令（`BufferLineCycleNext`、`BufferLineCyclePrev`、`BufferLineMoveNext`、
  `BufferLineMovePrev`、`BufferLineGoToBuffer`、`BufferLineTogglePin`、`BufferLineGroupToggle`、
  `BufferLineGroupClose`、`BufferLineCloseLeft`、`BufferLineCloseRight`、`BufferLineSortBy*`）以及
  `TablineTabRename`，按鍵設定不必修改，切換開關時兩邊都能用。
- 兩邊讀寫相同的 session 變數（見下表），切換後 buffer 順序、釘選、分頁名稱都會保留。

## 相容性（必須保留）

| 項目 | 格式 | 說明 |
|---|---|---|
| `vim.g.BufferlinePositions` | JSON：完整路徑陣列 | buffer 順序，沿用同名變數，舊 session 可直接還原 |
| `vim.g.BufferlinePinnedBuffers` | 以 `,` 連接的完整路徑 | 釘選，沿用同名變數；`session.lua` 的 SessionSavePre 會清空空值 |
| `vim.g.Tabline_session_data` | JSON：每個分頁的 `{ name, show_all_buffers, allowed_buffers }` | 分頁名稱；`telescope-tabs` 與 `user/tabpage.lua` 直接讀取 |
| `t:tabline_data` | 同上的單一分頁資料 | 分頁名稱的來源 |
| `:TablineTabRename` | 指令 | `user/tabpage.lua` 的 `<leader>tn` 使用 |
| `:BufferLineKill` / `:ForceBufferLineKill` | 指令 | `<C-w>` 等按鍵使用，改成依新模組的順序找相鄰 buffer |

## 架構

```
lua/user/core/tabline/
  init.lua      setup：建立 highlight、autocmd、指令，接上 lualine
  state.lua     buffer 順序（含釘選、排序、移動）、session 讀寫
  groups.lua    分類（沿用 user/bufferline.lua 的規則與快取）、收合、關閉整組
  render.lua    每個 buffer 的顯示片段快取、依寬度從目前 buffer 往兩側展開、截斷標記
  tabs.lua      分頁資料、命名、改名、顯示（只在分頁變動時更新 session 資料）
  offsets.lua   側欄 offset（含 edgy）
  highlights.lua highlight 定義（依 colorscheme 推導，與現有外觀一致）
  commands.lua  指令與滑鼠點擊處理
```

### 效能設計

- 每個 buffer 的顯示片段（圖示、名稱、修改標記、診斷）各自快取，只在該 buffer 的事件發生時重算。
- 修改狀態改變（`BufModifiedSet`）只更新那一個 buffer 的片段。
- 組合 tabline 時只處理畫面放得下的範圍：從目前 buffer 往兩側展開，填滿就停止。
- 讀其他 buffer 的選項一律用 `getbufvar`，不用 `vim.bo[b]`。
- 分頁區只在分頁新增、關閉、改名、切換時重算，並在此時更新 `Tabline_session_data`。

## 實作階段

1. **核心**：state、render（無分組）、tabs、highlights、lualine 接線；上一個／下一個、移動、跳第 N 個、關閉；session 相容。
2. **分組**：分類、排序、pill 分隔、收合、關閉整組。
3. **其他操作**：釘選、滑鼠、關閉左／右全部、排序指令。
4. **周邊顯示**：jumplist 按鈕、側欄 offset（含 edgy）、診斷數量、log buffer 規則。
5. **切換**：bufferline 外掛設定加上 `enabled` 開關（預設 `false`）；`bufferlinekill.lua` 依目前啟用的一方找相鄰 buffer；
   theme highlight、telescope-tabs 兩邊都能用；效能驗證與新舊對照測試。

每個階段結束都在試用的 nvim 實測，並與目前的 bufferline 外觀對照。

## 後續工作（不在這個 worktree）

- tabline.nvim（ESSO0428/tabline.nvim）的 `tabline_tabs()` 每次重畫都會執行 `highlight_groups()`（重設 highlight）
  與 `store_session_data()`（把所有分頁資料轉成 JSON 存進 `vim.g.Tabline_session_data`）。
  建議在 tabline.nvim repo 修核心：highlight 只在 setup 與 `ColorScheme` 時設定；session 資料只在分頁新增、
  關閉、改名與 `SessionSavePre` 時更新。之後在 master 上處理。
