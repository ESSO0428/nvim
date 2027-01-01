-- lualine 版 tabline：取代 bufferline.nvim + tabline.nvim。
-- 為什麼自己做：bufferline.nvim 已停止維護，且 buffer 多時修改狀態一變就整條重算（數十毫秒到數秒）；
-- 這裡以快取與只處理畫面放得下的範圍改善。動機與效能對照見 README 的 Tabline 一節。
-- 由 lua/plugins/ui.lua 的開關（use_bufferline = false）啟用；啟用時 bufferline 與 tabline.nvim 都不載入。
-- 提供與 bufferline 同名的指令，按鍵設定不必修改。
-- 設計說明與實測數據：docs/superpowers/specs/2026-12-29-lualine-tabline-design.md
local M = {}

local api, fn = vim.api, vim.fn
local state = require("user.core.tabline.state")
local render = require("user.core.tabline.render")
local tabs = require("user.core.tabline.tabs")
local highlights = require("user.core.tabline.highlights")
local groups = require("user.core.tabline.groups")
local offsets = require("user.core.tabline.offsets")
local jumplist = require("user.core.tabline.jumplist")
local missing = require("user.core.tabline.missing")

M.active = false

--- 重畫 tabline。
--- lualine 的 refresh 預設只把事件排進佇列，等 refresh_time 計時器（16ms）才重算；
--- 連按切換 buffer 時計時器排不到，tabline 會慢一拍。force = true 時當下立即重算
--- （BufEnter、BufModifiedSet、使用者指令）。session 載入期間一律走佇列，避免逐一重算。
---@param force boolean?
-- 整段結果的快取：任何會改變 tabline 內容的事件都經過 refresh()，把版本號加 1；
-- 版本號、目前 buffer、分頁排列、視窗寬度都沒變時直接回傳上次的字串（lualine 每秒的定時刷新等）
local generation = 0
local cache = { key = nil, str = nil }

local function refresh(force)
  generation = generation + 1
  local ok, lualine = pcall(require, "lualine")
  if ok then
    lualine.refresh({ place = { "tabline" }, force = force == true and vim.g.SessionLoad ~= 1 })
  else
    vim.cmd("redrawtabline")
  end
end

---------------------------------------------------------------------------
-- lualine 元件：buffer 列表 + 中間填滿 + 分頁，整行放在同一個元件。
-- 不讓 lualine 用 %= 撐開左右兩區：那段空白會套上 lualine_c 的背景色，
-- 與 bufferline 的透明 BufferLineFill 不同。這裡自己補滿寬度，lualine 的 %= 寬度就是 0。
---------------------------------------------------------------------------

--- 整行：[左側 offset][buffer 區塊][右側 offset][分頁]；jumplist 按鈕依設定放在 buffer 區塊左、右，
--- 或固定在整行的正中央
function M.component()
  local key = table.concat({ generation, api.nvim_get_current_buf(), tabs.signature(), vim.o.columns }, ":")
  if cache.key == key then
    return cache.str
  end
  local str = M.render()
  cache.key, cache.str = key, str
  return str
end

function M.render()
  local columns = vim.o.columns
  local tabs_str, tabs_width = tabs.render()
  local off = offsets.get()
  local area = columns - tabs_width - off.left_size - off.right_size

  -- anchor：畫面中心點在 buffer 區塊中的欄位（中央那一組依此置中）
  local extras = { anchor = math.floor(columns / 2) - off.left_size }
  local placement = jumplist.placement()
  if placement then
    local str, width = jumplist.render()
    if width > 0 then
      if placement == "center" then
        -- 按鈕片段結尾有一格空白，前面補一格讓左右對稱
        extras.center = { str = "%#BufferLineFill# " .. str, width = width + 1 }
      else
        extras[placement] = { str = str, width = width }
      end
    end
  end

  local buffers_str, buffers_width = render.buffers(area, extras)
  local fill = math.max(area - buffers_width, 0)
  return off.left .. buffers_str .. "%#BufferLineFill#" .. string.rep(" ", fill) .. off.right .. tabs_str
end

---------------------------------------------------------------------------
-- 操作（一律依畫面上的順序：分組後的順序）
---------------------------------------------------------------------------

--- 依顯示順序排列的 buffer（含收合組的 buffer）
---@return integer[] nav, integer? index 目前 buffer 的位置
local function nav_order()
  local nav = groups.arrange(state.visible())
  local current = api.nvim_get_current_buf()
  for i, buf in ipairs(nav) do
    if buf == current then
      return nav, i
    end
  end
  return nav, nil
end

--- 上一個／下一個：跳過收合組裡的 buffer（與 bufferline 相同）。
--- 目前 buffer 所在的組被收合時，bufferline 會沒有反應；這裡改成從目前位置往前／往後找最近看得到的 buffer。
---@param step integer
function M.cycle(step)
  local nav, i = nav_order()
  local n = #nav
  if n == 0 then
    return
  end
  local start = i or (step > 0 and 0 or n + 1)
  for k = 1, n do
    local idx = (start - 1 + step * k) % n + 1
    local buf = nav[idx]
    if buf ~= nav[i or 0] and not groups.is_hidden(buf) then
      api.nvim_set_current_buf(buf)
      return
    end
  end
end

--- 移動目前 buffer 的位置。分組模式下只在同一組內移動（bufferline 會依分組重排，跨組移動看不出效果）；
--- 到頭不循環（與 bufferline 的 move_wraps_at_ends = false 相同）
---@param step integer
function M.move(step)
  local nav, i = nav_order()
  if not i then
    return
  end
  local target = nav[i + step]
  if not target or groups.group_of(target) ~= groups.group_of(nav[i]) then
    return
  end
  state.swap(nav[i], target)
  render.mark_duplicates_dirty()
  refresh(true)
end

--- 跳到畫面上看得到的第 n 個（不含收合組裡的 buffer，與 bufferline 相同）
---@param n integer 第 n 個；-1 為最後一個
function M.go_to(n)
  local nav = vim.tbl_filter(function(buf)
    return not groups.is_hidden(buf)
  end, (nav_order()))
  local buf = n == -1 and nav[#nav] or nav[n]
  if buf then
    api.nvim_set_current_buf(buf)
  end
end

--- 關閉目前 buffer 左邊或右邊所有看得到的 buffer（依畫面順序，略過收合組；與 bufferline 相同，
--- 對每個 buffer 執行 close_command，也就是 ForceBufferLineKill：未存檔的修改會丟掉）
---@param direction "left" | "right"
function M.close_in_direction(direction)
  local visible = vim.tbl_filter(function(buf)
    return not groups.is_hidden(buf)
  end, (nav_order()))
  local current = api.nvim_get_current_buf()
  local i
  for k, buf in ipairs(visible) do
    if buf == current then
      i = k
    end
  end
  if not i then
    return
  end
  local targets = direction == "left" and vim.list_slice(visible, 1, i - 1) or vim.list_slice(visible, i + 1)
  for _, buf in ipairs(targets) do
    if api.nvim_buf_is_valid(buf) then
      vim.cmd(render.options.close_command:format(buf))
    end
  end
  refresh(true)
end

--- 排序方式（與 bufferline 的 sorters 相同）
local sort_keys = {
  directory = function(buf)
    return fn.fnamemodify(api.nvim_buf_get_name(buf), ":p")
  end,
  extension = function(buf)
    return fn.fnamemodify(api.nvim_buf_get_name(buf), ":e")
  end,
  -- 絕對路徑在前、相對路徑在後，再依路徑
  relative_directory = function(buf)
    local path = api.nvim_buf_get_name(buf)
    return (fn.fnamemodify(path, ":p") ~= path and "1" or "0") .. path
  end,
}

---@param by "directory" | "extension" | "relative_directory"
function M.sort_by(by)
  state.sort_by(sort_keys[by])
  render.mark_duplicates_dirty()
  refresh(true)
end

--- 關閉 buffer 前切到 tabline 上的相鄰 buffer（給 bufferlinekill.lua 用），規則與原本相同：
--- 是組內最後一個（且組內不只一個）或整體最後一個就往前，否則往後
---@param windows integer[]
function M.switch_to_neighbor(windows)
  local nav, i = nav_order()
  local target
  if not i then
    target = nav[1]
  else
    local same_group_next = nav[i + 1] and groups.group_of(nav[i + 1]) == groups.group_of(nav[i])
    local same_group_prev = nav[i - 1] and groups.group_of(nav[i - 1]) == groups.group_of(nav[i])
    if (same_group_prev and not same_group_next) or i == #nav then
      target = nav[i - 1]
    else
      target = nav[i + 1]
    end
  end
  if not target then
    return
  end
  for _, win in ipairs(windows) do
    if api.nvim_win_is_valid(win) then
      api.nvim_win_set_buf(win, target)
    end
  end
end

---------------------------------------------------------------------------
-- 滑鼠（statusline 的 %@ 點擊函式）
---------------------------------------------------------------------------

_G.UserTabline = _G.UserTabline or {}

function UserTabline.click(buf, _, button)
  if not api.nvim_buf_is_valid(buf) then
    return
  end
  if button == "l" then
    vim.cmd(render.options.left_mouse_command:format(buf))
  elseif button == "r" then
    vim.cmd(render.options.right_mouse_command:format(buf))
  end
end

function UserTabline.close(buf, _, button)
  if button == "l" and api.nvim_buf_is_valid(buf) then
    vim.cmd(render.options.close_command:format(buf))
  end
end

function UserTabline.tab(tabnr)
  vim.cmd(tabnr .. "tabnext")
end

--- 點截斷標記：往左（0）或往右（1）捲動
function UserTabline.scroll(direction, _, button)
  if button == "l" then
    render.scroll(direction)
    refresh(true)
  end
end

--- 點分組標籤：切換收合
function UserTabline.group(index, _, button)
  if button == "l" then
    groups.toggle_hidden_by_index(index)
    refresh(true)
  end
end

---------------------------------------------------------------------------
-- 指令（與 bufferline / tabline.nvim 同名）
---------------------------------------------------------------------------

-- tabline 上的拖曳：Neovim 內建會把目前分頁移到滑鼠下那一格的「分頁編號」，
-- 但 buffer 區、空白、分隔符號的編號是 0（移到最後）或 buffer 編號，點 buffer 時手滑一下分頁就亂跳。
-- 改成自己處理：從分頁名稱按下、拖到另一個分頁名稱上才移動（像瀏覽器分頁），其他情況不動；
-- 在 tabline 以外按下的拖曳（選取文字、調整視窗）照舊
local function create_mouse_mappings()
  local modes = { "n", "v", "o", "i" }
  local function tabline_shown()
    local show = vim.o.showtabline
    return show == 2 or (show == 1 and fn.tabpagenr("$") > 1)
  end
  -- 按下時記住是不是按在分頁名稱上（回傳原本的按鍵，點擊行為不變）
  local press_on_tab = false
  local press_in_tabline = false
  vim.keymap.set(modes, "<LeftMouse>", function()
    local pos = fn.getmousepos()
    press_in_tabline = pos.screenrow == 1 and tabline_shown()
    press_on_tab = press_in_tabline and tabs.tab_at(pos.screencol) ~= nil
    return "<LeftMouse>"
  end, { expr = true, desc = "Remember whether the click started on a tab label" })
  vim.keymap.set(modes, "<LeftDrag>", function()
    if not press_in_tabline then
      return "<LeftDrag>"
    end
    local pos = fn.getmousepos()
    local target = press_on_tab and pos.screenrow == 1 and tabs.tab_at(pos.screencol) or nil
    local current = fn.tabpagenr()
    if target and target ~= current then
      -- expr 對應裡不能改分頁（textlock），排到之後執行
      vim.schedule(function()
        vim.cmd("tabmove " .. (target < current and target - 1 or target))
        tabs.invalidate()
        refresh(true)
      end)
    end
    return ""
  end, { expr = true, desc = "Drag tabs in the tabline; ignore drags elsewhere on it" })
end

local function create_commands()
  local cmd = api.nvim_create_user_command
  cmd("BufferLineCycleNext", function() M.cycle(1) end, { force = true })
  cmd("BufferLineCyclePrev", function() M.cycle(-1) end, { force = true })
  cmd("BufferLineMoveNext", function() M.move(1) end, { force = true })
  cmd("BufferLineMovePrev", function() M.move(-1) end, { force = true })
  cmd("BufferLineCloseLeft", function() M.close_in_direction("left") end, { force = true })
  cmd("BufferLineCloseRight", function() M.close_in_direction("right") end, { force = true })
  cmd("BufferLineSortByDirectory", function() M.sort_by("directory") end, { force = true })
  cmd("BufferLineSortByExtension", function() M.sort_by("extension") end, { force = true })
  cmd("BufferLineSortByRelativeDirectory", function() M.sort_by("relative_directory") end, { force = true })
  cmd("BufferLineGoToBuffer", function(opts)
    M.go_to(tonumber(opts.args) or 1)
  end, { nargs = 1, force = true })
  cmd("TablineTabRename", function(opts)
    tabs.rename(opts.args)
    refresh(true)
  end, { nargs = 1, force = true })

  local function complete_groups()
    return groups.names(state.get())
  end
  cmd("BufferLineGroupToggle", function(opts)
    groups.toggle_hidden(opts.args)
    refresh(true)
  end, { nargs = 1, complete = complete_groups, force = true })
  cmd("BufferLineGroupClose", function(opts)
    groups.close(opts.args, state.get())
    refresh(true)
  end, { nargs = 1, complete = complete_groups, force = true })
  cmd("BufferLineTogglePin", function()
    local buf = api.nvim_get_current_buf()
    if fn.getbufvar(buf, "&buflisted") == 1 then
      groups.toggle_pin(buf)
      refresh(true)
    end
  end, { force = true })
  -- 執行中開關分組（預設值：lua/user/bufferline.lua 的 Nvim.builtin.bufferline.groups_enabled）
  cmd("BufferLineGroupsToggle", function()
    groups.enabled = not groups.enabled
    groups.invalidate()
    refresh(true)
    vim.notify("tabline 分組：" .. (groups.enabled and "開啟" or "關閉"))
  end, { force = true })
end

---------------------------------------------------------------------------
-- autocmd
---------------------------------------------------------------------------

local function create_autocmds()
  local group = api.nvim_create_augroup("UserTabline", { clear = true })
  local au = function(events, callback, opts)
    opts = opts or {}
    opts.group, opts.callback = group, callback
    api.nvim_create_autocmd(events, opts)
  end

  -- buffer 清單改變
  au({ "BufAdd", "BufDelete", "BufWipeout" }, function(args)
    state.mark_dirty()
    render.invalidate(args.buf)
    render.mark_duplicates_dirty()
    if args.event == "BufWipeout" then
      groups.forget(args.buf)
    else
      groups.invalidate(args.buf)
    end
    refresh()
  end)

  -- 分組：filetype 可能決定分組
  au("FileType", function(args)
    groups.invalidate(args.buf)
    refresh()
  end)
  -- 進入 buffer：展開所在的組（toggle_hidden_on_enter）、收合 auto_close 的其他組
  -- 切換 buffer 時立即重畫（目前 buffer 的標示要跟上）
  au("BufEnter", function(args)
    groups.on_enter(args.buf)
    render.reset_view() -- 捲動過的畫面回到以目前 buffer 為中心
    refresh(true)
  end)
  au("OptionSet", function()
    state.mark_dirty()
    render.mark_duplicates_dirty()
    refresh()
  end, { pattern = "buflisted" })

  -- 名稱改變
  au("BufFilePost", function(args)
    render.invalidate(args.buf)
    groups.invalidate(args.buf)
    refresh()
  end)

  -- 修改狀態改變：片段已依修改狀態快取，只要重畫
  au("BufModifiedSet", function(args)
    if fn.getbufvar(args.buf, "&buflisted") == 1 then
      refresh(true)
    end
  end)

  -- 分頁改變
  au({ "TabNew", "TabClosed" }, function(args)
    if args.event == "TabClosed" then
      for _, tab in ipairs(groups.cached_tabs()) do
        if not api.nvim_tabpage_is_valid(tab) then
          groups.forget_tab(tab)
        end
      end
    end
    tabs.invalidate()
    tabs.store_session_data()
    refresh()
  end)
  au("TabEnter", function()
    tabs.invalidate()
    refresh()
  end)
  -- :tabmove 沒有對應的 autocmd：每次處理完指令（SafeState）比對分頁排列，有變動就立即重畫
  au("SafeState", function()
    if vim.g.SessionLoad ~= 1 and tabs.check_changed() then
      refresh(true)
    end
  end)
  au("VimResized", function()
    tabs.invalidate()
    refresh()
  end)
  -- 檔案不存在：非同步檢查，結果改變時才重畫
  local function on_missing_change()
    refresh()
  end
  au("BufNewFile", function(args)
    missing.mark_new(args.buf)
  end)
  au("BufWritePost", function(args)
    missing.mark_written(args.buf, on_missing_change)
  end)
  au("BufEnter", function(args)
    missing.check(args.buf, on_missing_change)
  end)
  au("FocusGained", function()
    missing.check_all(state.get(), on_missing_change)
  end)
  au("BufWipeout", function(args)
    missing.forget(args.buf)
  end)
  missing.start_timer(state.get, on_missing_change)
  -- 啟動時（含 session 還原的 buffer）檢查一次
  vim.schedule(function()
    missing.check_all(state.get(), on_missing_change)
  end)

  -- 診斷數量：只在診斷改變時重算（insert 模式中依 update_in_insert 延後到離開 insert）
  au("DiagnosticChanged", function()
    require("user.core.tabline.diagnostics").mark_dirty()
    refresh()
  end)
  au("InsertLeave", function()
    refresh()
  end)

  -- 側欄（offset）開關、調整寬度；視窗顯示的 buffer 改變（Visible 狀態的顏色）
  au({ "WinResized", "WinNew", "WinClosed", "WinEnter", "WinLeave", "BufWinEnter" }, function()
    refresh()
  end)

  -- session
  au("SessionLoadPost", function()
    state.restore_positions()
    groups.restore_pinned()
    groups.invalidate()
    tabs.restore_session_data()
    groups.restore_collapsed()
    render.invalidate_all()
    refresh()
  end)
  au("User", function()
    tabs.store_session_data()
  end, { pattern = "SessionSavePre" })
  au("VimLeavePre", function()
    tabs.store_session_data()
  end)

  au("ColorScheme", function()
    highlights.setup()
    render.invalidate_all()
    tabs.invalidate()
    refresh()
  end)
end

---------------------------------------------------------------------------

--- lualine.setup 的 tabline 設定
function M.lualine_tabline()
  local component = function(f)
    return { f, padding = 0, separator = "", draw_empty = true }
  end
  return {
    lualine_a = {},
    lualine_b = {},
    lualine_c = { component(M.component) },
    lualine_x = {},
    lualine_y = {},
    lualine_z = {},
  }
end

function M.setup()
  M.active = true
  -- 與 bufferline.nvim（event = "User FileOpened"）相同：開第一個真正的檔案之前不顯示 tabline，
  -- 剛開 nvim 時不會出現只有 [No Name] 的 tabline（showtabline = 1：只有一個分頁時不顯示）。
  -- FileOpened 由 user/core/autocmds.lua 觸發一次後刪掉 _file_opened 群組；群組不在表示已經開過檔案
  -- （例如 `nvim file`：開檔比 lualine 載入早）。lualine.setup 會把 showtabline 設成 2，這裡在它之後覆蓋。
  local file_opened = not pcall(api.nvim_get_autocmds, { group = "_file_opened" })
  if file_opened then
    vim.o.showtabline = 2
  else
    vim.o.showtabline = 1
    api.nvim_create_autocmd("User", {
      pattern = "FileOpened",
      once = true,
      callback = function()
        vim.o.showtabline = 2
      end,
    })
  end
  -- 原本在 tabline.nvim 的設定裡：session 要存分頁與全域變數（buffer 順序、分頁名稱都在 vim.g）
  vim.opt.sessionoptions:append({ "tabpages", "globals" })
  vim.opt.guioptions:remove("e")
  render.load_options()
  -- builtin/bufferline.lua 的 jumplist 按鈕在 <C-o> / <C-i> 後會呼叫這個函式，讓按鈕的可用狀態更新
  _G.BufferlineCacheInvalidate = function()
    refresh(true)
  end
  highlights.setup()
  groups.load()
  state.restore_positions()
  groups.restore_pinned()
  tabs.restore_session_data()
  groups.restore_collapsed()
  create_commands()
  create_autocmds()
  create_mouse_mappings()
end

return M
