-- 檔案不存在的 buffer（例如在外部被刪除、git 切到沒有這個檔案的分支）。
-- 用 :e 開啟、還沒存檔的新檔案（BufNewFile）不算。
-- 效能：用非同步的 vim.uv.fs_stat 在背景檢查，結果快取；只在以下時機檢查，重畫時只讀快取：
--   - 進入 buffer（只檢查那一個）
--   - 切回 Neovim（FocusGained，檢查全部）
--   - 定時（Nvim.builtin.bufferline.missing_check_interval 秒，預設 30；0 關閉定時檢查）
-- 存檔後（BufWritePost）直接視為存在，不用檢查。
-- 開關：Nvim.builtin.bufferline.missing_files（預設 true）。
local M = {}

local api, fn, uv = vim.api, vim.fn, vim.uv

---@type table<integer, boolean>
local missing = {}
---@type table<integer, boolean> 還沒存檔的新檔案（BufNewFile）
local new_file = {}
local timer = nil

function M.enabled()
  return vim.tbl_get(Nvim or {}, "builtin", "bufferline", "missing_files") ~= false
end

---@param buf integer
---@return boolean
function M.is_missing(buf)
  return M.enabled() and missing[buf] == true
end

local function set_missing(buf, value, on_change)
  if (missing[buf] == true) ~= value then
    missing[buf] = value or nil
    on_change(buf)
  end
end

--- 非同步檢查一個 buffer，結果改變時呼叫 on_change(buf)
---@param buf integer
---@param on_change fun(buf: integer)
function M.check(buf, on_change)
  if not M.enabled() or not api.nvim_buf_is_valid(buf) or new_file[buf] then
    return
  end
  if fn.getbufvar(buf, "&buftype") ~= "" then
    return
  end
  local name = api.nvim_buf_get_name(buf)
  if name == "" then
    return
  end
  uv.fs_stat(name, function(_, stat)
    vim.schedule(function()
      if api.nvim_buf_is_valid(buf) and not new_file[buf] then
        set_missing(buf, stat == nil, on_change)
      end
    end)
  end)
end

---@param bufs integer[]
---@param on_change fun(buf: integer)
function M.check_all(bufs, on_change)
  for _, buf in ipairs(bufs) do
    M.check(buf, on_change)
  end
end

--- 用 :e 開啟不存在的檔案（BufNewFile）
function M.mark_new(buf)
  new_file[buf] = true
end

--- 存檔後：檔案一定存在，也不再是新檔案
function M.mark_written(buf, on_change)
  new_file[buf] = nil
  set_missing(buf, false, on_change)
end

function M.forget(buf)
  missing[buf], new_file[buf] = nil, nil
end

--- 啟動定時檢查
---@param get_bufs fun(): integer[]
---@param on_change fun(buf: integer)
function M.start_timer(get_bufs, on_change)
  if timer then
    timer:stop()
    timer:close()
    timer = nil
  end
  local interval = vim.tbl_get(Nvim or {}, "builtin", "bufferline", "missing_check_interval")
  interval = tonumber(interval) or 30
  if not M.enabled() or interval <= 0 then
    return
  end
  timer = uv.new_timer()
  timer:start(interval * 1000, interval * 1000, vim.schedule_wrap(function()
    M.check_all(get_bufs(), on_change)
  end))
end

return M
