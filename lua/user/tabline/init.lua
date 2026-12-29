-- lualine 版 tabline：取代 bufferline.nvim + tabline.nvim。
-- 由 lua/plugins/ui.lua 的開關（use_bufferline = false）啟用；啟用時 bufferline 與 tabline.nvim 都不載入。
-- 提供與 bufferline 同名的指令，按鍵設定不必修改。
-- 設計說明：docs/superpowers/specs/2026-12-29-lualine-tabline-design.md
local M = {}

local api, fn = vim.api, vim.fn
local state = require("user.tabline.state")
local render = require("user.tabline.render")
local tabs = require("user.tabline.tabs")
local highlights = require("user.tabline.highlights")
local groups = require("user.tabline.groups")

M.active = false

--- 重畫 tabline。
--- lualine 的 refresh 預設只把事件排進佇列，等 refresh_time 計時器（16ms）才重算；
--- 連按切換 buffer 時計時器排不到，tabline 會慢一拍。force = true 時當下立即重算
--- （BufEnter、BufModifiedSet、使用者指令）。session 載入期間一律走佇列，避免逐一重算。
---@param force boolean?
local function refresh(force)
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

function M.component()
  local columns = vim.o.columns
  local tabs_str, tabs_width = tabs.render()
  local buffers_str, buffers_width = render.buffers(columns - tabs_width)
  local fill = math.max(columns - tabs_width - buffers_width, 0)
  return buffers_str .. "%#BufferLineFill#" .. string.rep(" ", fill) .. tabs_str
end

---------------------------------------------------------------------------
-- 操作（一律依畫面上的順序：分組後的順序）
---------------------------------------------------------------------------

--- 依顯示順序排列的 buffer（含收合組的 buffer）
---@return integer[] nav, integer? index 目前 buffer 的位置
local function nav_order()
  local nav = groups.arrange(state.get())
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

local function create_commands()
  local cmd = api.nvim_create_user_command
  cmd("BufferLineCycleNext", function() M.cycle(1) end, { force = true })
  cmd("BufferLineCyclePrev", function() M.cycle(-1) end, { force = true })
  cmd("BufferLineMoveNext", function() M.move(1) end, { force = true })
  cmd("BufferLineMovePrev", function() M.move(-1) end, { force = true })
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
  au("VimResized", function()
    tabs.invalidate()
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
  vim.o.showtabline = 2
  -- 原本在 tabline.nvim 的設定裡：session 要存分頁與全域變數（buffer 順序、分頁名稱都在 vim.g）
  vim.opt.sessionoptions:append({ "tabpages", "globals" })
  vim.opt.guioptions:remove("e")
  highlights.setup()
  groups.load()
  state.restore_positions()
  groups.restore_pinned()
  tabs.restore_session_data()
  groups.restore_collapsed()
  create_commands()
  create_autocmds()
end

return M
