-- buffer 顯示順序。
-- 順序存在 vim.g.BufferlinePositions（JSON：完整路徑陣列），與 bufferline.nvim 的格式相同，
-- 所以新舊 tabline 可以讀同一份 session。
local M = {}

local fn = vim.fn
local POSITIONS_KEY = "BufferlinePositions"

---@type integer[]
M.order = {}
local dirty = true

local function is_listed(buf)
  return vim.api.nvim_buf_is_valid(buf) and fn.getbufvar(buf, "&buflisted") == 1
end

--- buffer 清單可能改變時呼叫（BufAdd、BufDelete、buflisted 改變…），下次取用時才重新整理
function M.mark_dirty()
  dirty = true
end

--- 目前的順序：保留既有順序，移除已不存在的 buffer，新的 buffer 依編號附加在最後
---@return integer[]
function M.get()
  if not dirty then
    return M.order
  end
  dirty = false

  local seen, order = {}, {}
  for _, buf in ipairs(M.order) do
    if not seen[buf] and is_listed(buf) then
      seen[buf] = true
      order[#order + 1] = buf
    end
  end
  for _, info in ipairs(fn.getbufinfo({ buflisted = 1 })) do
    if not seen[info.bufnr] then
      seen[info.bufnr] = true
      order[#order + 1] = info.bufnr
    end
  end
  M.order = order
  return order
end

--- 套用 Nvim.builtin.bufferline.options.custom_filter（與 bufferline.nvim 共用，例如 log buffer 只在最後一個分頁顯示）
--- 後，畫面上要顯示的 buffer。每次傳入新的清單 table，custom_filter 以 table 為 key 的快取每次都會重新判斷
---@return integer[]
function M.visible()
  local order = M.get()
  local filter = vim.tbl_get(Nvim or {}, "builtin", "bufferline", "options", "custom_filter")
  if type(filter) ~= "function" then
    return order
  end
  local nums = vim.list_slice(order)
  local result = {}
  for _, buf in ipairs(nums) do
    local ok, keep = pcall(filter, buf, nums)
    if not ok or keep then
      result[#result + 1] = buf
    end
  end
  return result
end

---@param buf integer
---@return integer? index
function M.index_of(buf)
  for i, b in ipairs(M.get()) do
    if b == buf then
      return i
    end
  end
  return nil
end

--- 順序被使用者改變（移動、排序）後存起來
function M.save_positions()
  local paths = {}
  for _, buf in ipairs(M.get()) do
    paths[#paths + 1] = vim.api.nvim_buf_get_name(buf)
  end
  vim.g[POSITIONS_KEY] = vim.json.encode(paths)
end

--- 依 vim.g.BufferlinePositions 還原順序（session 載入後、模組啟動時）
function M.restore_positions()
  local str = vim.g[POSITIONS_KEY]
  if type(str) ~= "string" or str == "" then
    return
  end
  local ok, paths = pcall(vim.json.decode, str)
  if not ok or type(paths) ~= "table" then
    return
  end
  local order = {}
  for _, path in ipairs(paths) do
    if type(path) == "string" and path ~= "" then
      local buf = fn.bufnr("^" .. fn.fnameescape(path) .. "$")
      if buf ~= -1 then
        order[#order + 1] = buf
      end
    end
  end
  M.order = order
  dirty = true
end

--- 交換兩個 buffer 的位置（分組模式下只在同一組內移動，交換即可反映在畫面上）
---@param a integer buffer
---@param b integer buffer
function M.swap(a, b)
  local order = M.get()
  local ia, ib = M.index_of(a), M.index_of(b)
  if not ia or not ib then
    return
  end
  order[ia], order[ib] = order[ib], order[ia]
  M.save_positions()
end

--- 依 key 排序後存起來（與 bufferline 的 BufferLineSortBy* 相同的比較方式）；
--- key 相同時維持原本的先後（bufferline 用的 table.sort 不保證這點）
---@param key fun(buf: integer): any
function M.sort_by(key)
  local order = M.get()
  local keys, pos = {}, {}
  for i, buf in ipairs(order) do
    keys[buf], pos[buf] = key(buf), i
  end
  table.sort(order, function(a, b)
    if keys[a] ~= keys[b] then
      return keys[a] < keys[b]
    end
    return pos[a] < pos[b]
  end)
  M.save_positions()
end

---@param from integer
---@param to integer
function M.move(from, to)
  local order = M.get()
  if from == to or not order[from] or not order[to] then
    return
  end
  local buf = table.remove(order, from)
  table.insert(order, to, buf)
  M.save_positions()
end

return M
