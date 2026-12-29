# 以 lualine 重寫 tabline（取代 bufferline.nvim + tabline.nvim）

- 分支：`worktree-lualine-tabline`（worktree：`.claude/worktrees/lualine-tabline`）
- 試用：`NVIM_APPNAME=nvim-lualine-tabline nvim`（外掛目錄與主設定共用，**不要**在試用的 nvim 執行 `:Lazy update/sync/restore`）

## 目標

1. 用 lualine 的 `tabline` 區塊顯示整合後的 tabline：左邊 buffer 列表、右邊分頁。
2. 取代 bufferline.nvim 與 tabline.nvim，但保留退路：`lua/plugins/ui.lua` 開頭的 `use_bufferline`
   決定 bufferline 外掛設定的 `enabled`。`false`（預設）用新的 lualine tabline；`true` 回到原本的
   bufferline + tabline.nvim。
3. buffer 修改狀態切換時，tabline 重算成本 < 1 ms（目前約 90 ms，舊版曾達 2 s）。
4. 外觀盡量與現在相同。

## 已確認的範圍

| 類別 | 項目 |
|---|---|
| 顯示 | jumplist 上一步／下一步按鈕；側欄 offset（含 edgy 自動補上）；buffer 圖示、名稱、修改標記、關閉按鈕、目前指示條；`.md` 不顯示副檔名、名稱截斷、同名加上層目錄；診斷數量；分組（含 pill 分隔、收合）；左右截斷標記與數量；右側分頁（數字累加命名、可改名、可點擊）；log buffer 只在最後一個分頁顯示 |
| 操作 | 上一個／下一個；移動位置；跳第 N 個／最後一個；關閉（保留視窗配置）；分組展開收合、關閉整組；釘選；滑鼠（左鍵切換、右鍵垂直分割、關閉按鈕、點分頁）；關閉左／右全部；依目錄、副檔名、相對目錄排序；分頁改名 |
| 不做 | 挑選模式（`BufferLinePick` / `BufferLinePickClose`）：第一版不做 |

### 實作過程中新增的功能與選項

| 功能 | 選項（未設定時的預設） | 設定位置 |
|---|---|---|
| 分組開關（執行中可用 `:BufferLineGroupsToggle`） | `groups_enabled`（true） | `lua/user/bufferline.lua` |
| 用 `:b`、Telescope 開啟收合組裡的 buffer 時是否展開 | `toggle_hidden_on_enter`（true） | 同上，`groups.options` |
| 最左邊那一組的標籤被捲出畫面時固定在最左邊 | `sticky_label`（false） | 同上 |
| 每個分頁各自的收合狀態（`t:tabline_data.collapsed_groups`） | `collapse_per_tab`（false） | 同上 |
| 收合狀態存進 session | `persist_collapsed`（false） | 同上 |
| 每個分頁各自的釘選（`t:tabline_data.pinned`，跟著 session 保存） | `pin_per_tab`（false） | 同上 |
| 點截斷標記捲動；捲到盡頭時接回另一端 | `scroll_wrap`（false） | `lua/user/builtin/bufferline.lua` 的 options |
| 截斷標記的位置：兩端或畫面中央（jumplist 按鈕外側） | `trunc_marker_position`（"edge"） | 同上 |
| 釘選固定在 buffer 區塊最左邊，不隨捲動移動；放不下時回到一般排列 | `pinned_fixed`（false） | 同上 |
| jumplist 按鈕：左／中／右 | `jumplist_buttons`（不顯示） | `Nvim.builtin.bufferline` |
| 檔案不存在的 buffer 加刪除線 | `missing_files`（true）、`missing_check_interval`（30 秒） | 同上 |
| `Nvim.builtin.bufferline.highlights` 覆寫（與 bufferline 共用） | — | 同上 |

收合組裡的 buffer 在上一個／下一個、跳第 N 個時會跳過（與 bufferline 相同）；目前所在的組被收合時，
上一個／下一個改成跳到最近看得到的 buffer（bufferline 在這種情況會沒有反應）。

## 新舊切換

- 只有一個開關：`lua/plugins/ui.lua` 的 `use_bufferline`（決定 bufferline 外掛設定的 `enabled`）。
  tabline.nvim 是 bufferline 的 dependency，跟著一起啟用或停用。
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
  init.lua         setup、指令（與 bufferline 同名）、滑鼠點擊、autocmd、lualine 元件、整段快取
  state.lua        buffer 順序（移動、排序、session 讀寫）、套用 custom_filter
  groups.lua       分組（讀 Nvim.builtin.bufferline.options.groups）、釘選、收合狀態（分頁 / session）
  render.lua       每個 buffer 的片段快取、從目前 buffer 往兩側排版、分組標籤、截斷標記與捲動、中央區塊
  tabs.lua         分頁資料、命名、改名、顯示（依分頁排列快取，只在分頁變動時寫 session 資料）
  offsets.lua      側欄 offset（讀 options.offsets，含 edgy 補上的項目）
  jumplist.lua     jumplist 按鈕（用 options.custom_areas.left 的片段）
  diagnostics.lua  診斷統計（DiagnosticChanged 時重算並快取）
  missing.lua      檔案不存在的檢查（非同步 fs_stat）
  highlights.lua   highlight（依 colorscheme 推導，最後套用 Nvim.builtin.bufferline.highlights）
```

設定檔維持原位，與 bufferline 共用：圖示、寬度、highlight、offset、custom_filter 等在
`lua/user/builtin/bufferline.lua`；分組規則與分組選項在 `lua/user/bufferline.lua`。

### 效能設計

- 每個 buffer 的顯示片段（圖示、名稱、修改標記、診斷）各自快取，只在該 buffer 的事件發生時重算。
- 修改狀態改變（`BufModifiedSet`）只更新那一個 buffer 的片段。
- 組合 tabline 時只處理畫面放得下的範圍：從目前 buffer 往兩側展開，填滿就停止。
- 讀其他 buffer 的選項一律用 `getbufvar`，不用 `vim.bo[b]`。
- 分頁區只在分頁新增、關閉、改名、切換時重算，並在此時更新 `Tabline_session_data`。
- 整條 tabline 的字串快取：key 為「版本號、目前 buffer、分頁排列、視窗寬度」；會改變內容的事件都經過
  `refresh()` 把版本號加 1。lualine 每秒的定時刷新、內容沒變的刷新都直接回傳快取。
- 診斷統計只在 `DiagnosticChanged` 時重算（insert 模式依 `update_in_insert` 延後）。
- 檔案是否存在用非同步 `fs_stat` 在背景檢查，結果有變化才重畫。
- `:tabmove` 沒有 autocmd：在 `SafeState` 比對分頁排列，有變化才重畫並更新 session 資料。

## 實作階段

1. **核心**：state、render（無分組）、tabs、highlights、lualine 接線；上一個／下一個、移動、跳第 N 個、關閉；session 相容。
2. **分組**：分類、排序、pill 分隔、收合、關閉整組。
3. **其他操作**：釘選、滑鼠、關閉左／右全部、排序指令。
4. **周邊顯示**：jumplist 按鈕、側欄 offset（含 edgy）、診斷數量、log buffer 規則。
5. **切換**：bufferline 外掛設定加上 `enabled` 開關（預設 `false`）；`bufferlinekill.lua` 依目前啟用的一方找相鄰 buffer；
   theme highlight、telescope-tabs 兩邊都能用；效能驗證與新舊對照測試。

每個階段結束都在試用的 nvim 實測，並與目前的 bufferline 外觀對照。五個階段都已完成。

## 實測結果

### 條件

- 同一台主機，Neovim 0.12.3，視窗 236 欄。
- 138 個 buffer（取自實際工作的專案），其中 60 個各有 2 筆診斷（1 錯誤 + 1 警告）。
- 目前 buffer 停在 688 行、337 行是表格的 markdown：讀其他 buffer 選項（`vim.bo[b]`）最慢的情況。
- 「master」是 bufferline.nvim + tabline.nvim，已包含 `custom_filter` 的修正（修正前，修改狀態改變一次約 2 秒）。
- 量法：master 觸發 `BufferlineRenderCache` 群組的事件後 `nvim_eval_statusline(vim.o.tabline)`；
  lualine 版呼叫元件，或觸發真正的事件（包含 lualine 的立即刷新與其他外掛的處理）後再呼叫元件。

### 原始數據（ms，兩輪；第 2 輪主機負載較高，兩邊都慢約一倍）

| 項目 | master 第 1 輪 | master 第 2 輪 | lualine 版第 1 輪 | lualine 版第 2 輪 |
|---|---|---|---|---|
| 平常重畫 | 0.533 | 1.400 | 0.0047 | 0.0052 |
| 完整重算一次 | 109.57 | 64.15 | 0.802 | 2.116 |
| 修改狀態改變後 | 109.57 | 64.15 | 3.778 | 11.013 |
| 診斷改變後 | 57.21 | 46.28 | 1.579 | 3.301 |
| lualine 立即刷新 tabline | — | — | 0.710 | 1.842 |

master 沒有「修改狀態改變只更新一個 buffer」的路徑，修改狀態改變就是一次完整重算，所以兩列數字相同。
lualine 版的「修改狀態改變後」包含 lualine 的立即刷新與其他外掛對 `BufModifiedSet` 的處理，倍數是低估的。

### 各項快的原因

| 項目 | master | lualine 版 |
|---|---|---|
| 平常重畫 | bufferline 的字串有快取，但 tabline.nvim 的分頁區每次都重建十幾個 highlight，並把所有分頁資料轉成 JSON | 整段字串快取；分頁區依分頁排列快取，session 資料只在分頁變動時寫入 |
| 完整重算 | 138 個 buffer 全部建物件再依寬度裁掉；每個 buffer 用 `vim.bo[b]` 讀 4 個選項（切換 buffer context，停在大型 markdown 時每次約 0.1 ms）；每次重新判斷同名檔案、重新分組 | 只處理放得下的範圍（約 10 個）；片段依狀態 / 修改 / 診斷快取；名稱與圖示只在 buffer 第一次出現時算；讀選項用 `getbufvar`；同名前綴與分組結果快取 |
| 修改狀態改變 | 清空整個快取再完整重算 | 片段本來就依修改狀態分開快取，只換掉目前 buffer 的片段；unlisted buffer 略過 |
| 診斷改變 | 清空整個快取再完整重算，每次重算都呼叫 `vim.diagnostic.get()` 統計所有 buffer | 統計只在 `DiagnosticChanged` 時算一次；只有診斷變了的 buffer 才重建片段 |

結論：常見操作約快數十到上百倍；更重要的是最慢的情況從 46 到 110 ms（看得到的卡頓，先前還量過 249 ms）
降到 2 到 11 ms，在一個 60 fps 畫面（約 16 ms）以內。數字會隨主機負載與 NFS 變動，以上為一次實測。

## 後續工作（不在這個 worktree）

- tabline.nvim（ESSO0428/tabline.nvim）的 `tabline_tabs()` 每次重畫都會執行 `highlight_groups()`（重設 highlight）
  與 `store_session_data()`（把所有分頁資料轉成 JSON 存進 `vim.g.Tabline_session_data`）。
  建議在 tabline.nvim repo 修核心：highlight 只在 setup 與 `ColorScheme` 時設定；session 資料只在分頁新增、
  關閉、改名與 `SessionSavePre` 時更新。之後在 master 上處理。
