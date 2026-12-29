-- 分組與釘選。直接讀 Nvim.builtin.bufferline.options.groups（lua/user/bufferline.lua 設定），
-- 與 bufferline.nvim 共用同一份分組規則；matcher(buf) 的呼叫方式也相同（buf 有 id、name、path…）。
-- 行為與 bufferline 相同：
--   - 組的順序依 items 的順序；釘選（pinned）永遠第一，ungrouped 最後
--   - 組內保留 buffer 原本的相對順序
--   - 標籤 " █名稱█ "，收合時加數量 "(n)"；釘選與內建 ungrouped 沒有標籤
-- 開關：Nvim.builtin.bufferline.groups_enabled（預設 true），執行中可用 :BufferLineGroupsToggle 切換。
-- 釘選不受開關影響（關閉分組時釘選的 buffer 仍排在最前面）。
local M = {}

local api, fn = vim.api, vim.fn

local PINNED_ID, UNGROUPED_ID = "pinned", "ungrouped"
local PINNED_KEY = "BufferlinePinnedBuffers"

---@class TablineGroup
---@field id string
---@field name string 指令用的名稱（非英數字元換成 _，與 bufferline 相同）
---@field display_name string
---@field priority integer
---@field position integer 在設定清單中的先後（priority 相同時依此排序）
---@field index integer 排序後的編號（點擊標籤用，不會重複）
---@field matcher fun(buf: table): boolean?
---@field icon string?
---@field hidden boolean
---@field auto_close boolean?
---@field pill boolean 是否顯示標籤

---@type TablineGroup[] 依 priority 排序
local groups = {}
---@type table<string, TablineGroup>
local by_id = {}
---@type table<integer, string> buffer -> group id 快取
local group_of_cache = {}
---@type table<integer, boolean> 釘選的 buffer
local pinned = {}

M.enabled = true

local function format_name(name)
  return (name:gsub("[^%w]+", "_"))
end

--- 依 Nvim.builtin.bufferline 的設定建立分組（setup 時呼叫一次）
function M.load()
  local builtin = Nvim and Nvim.builtin and Nvim.builtin.bufferline or {}
  M.enabled = builtin.groups_enabled ~= false
  local conf = vim.tbl_get(builtin, "options", "groups") or {}
  M.options = conf.options or {}
  local items = conf.items or {}

  groups, by_id, group_of_cache = {}, {}, {}

  local has_pinned = vim.iter(items):any(function(item)
    return item.id == PINNED_ID or item.name == PINNED_ID
  end)
  local function add(item, priority, pill_default)
    local name = format_name(item.name)
    local g = {
      id = item.id or name,
      name = name,
      display_name = item.name,
      priority = item.priority or priority,
      position = #groups + 1,
      matcher = item.matcher,
      icon = item.icon,
      hidden = item.hidden == true,
      auto_close = item.auto_close,
      pill = pill_default,
    }
    -- 不要標籤：separator = { style = "none" }（或 false）；其他一律用 pill 標籤
    if item.separator and (item.separator.style == "none" or item.separator.style == false) then
      g.pill = false
    end
    by_id[g.id] = g
    groups[#groups + 1] = g
  end

  for i, item in ipairs(items) do
    if item.name then
      add(item, has_pinned and i or i + 1, true)
    end
  end
  if not by_id[PINNED_ID] then
    add({ id = PINNED_ID, name = PINNED_ID, icon = "📌" }, 1, false)
  end
  if not by_id[UNGROUPED_ID] then
    -- 與 lua/plugins/ui.lua（bufferline 模式）相同：ungrouped 也用 pill 標籤
    add({ id = UNGROUPED_ID, name = UNGROUPED_ID }, #groups + 1, true)
  end
  table.sort(groups, function(a, b)
    -- priority 可能重複（例如 Tests 明確設定 priority = 2，與自動編號的 Dotfiles 相同）：
    -- 相同時依設定清單的先後，排序結果固定
    if a.priority ~= b.priority then
      return a.priority < b.priority
    end
    return a.position < b.position
  end)
  for i, g in ipairs(groups) do
    g.index = i
  end
end

---------------------------------------------------------------------------
-- 分類
---------------------------------------------------------------------------

---@param buf integer
---@return string group id
function M.group_of(buf)
  if pinned[buf] then
    return PINNED_ID
  end
  if not M.enabled then
    return UNGROUPED_ID
  end
  local cached = group_of_cache[buf]
  if cached then
    return cached
  end
  local path = api.nvim_buf_get_name(buf)
  local info = {
    id = buf,
    name = fn.fnamemodify(path, ":t"),
    path = path,
    modified = fn.getbufvar(buf, "&modified") == 1,
    buftype = fn.getbufvar(buf, "&buftype"),
  }
  local result = UNGROUPED_ID
  for _, g in ipairs(groups) do
    if g.id ~= PINNED_ID and type(g.matcher) == "function" then
      local ok, matched = pcall(g.matcher, info)
      if ok and matched then
        result = g.id
        break
      end
    end
  end
  group_of_cache[buf] = result
  return result
end

--- buffer 改名、改 filetype、新增或刪除時重新分類
function M.invalidate(buf)
  if buf then
    group_of_cache[buf] = nil
  else
    group_of_cache = {}
  end
end

---@param buf integer
---@return string? 組的圖示（顯示在 buffer 名稱前，例如 📌）
function M.icon_of(buf)
  local g = by_id[M.group_of(buf)]
  return g and g.icon or nil
end

---------------------------------------------------------------------------
-- 顯示順序
---------------------------------------------------------------------------

--- 依分組重排 buffer 順序
---@param order integer[] 原本的順序
---@return integer[] nav 依顯示順序排列的所有 buffer（含收合組的 buffer，給上一個／下一個用）
---@return {group: TablineGroup, bufs: integer[]}[] sections 每個非空的組
function M.arrange(order)
  local buckets = {}
  for _, buf in ipairs(order) do
    local id = M.group_of(buf)
    buckets[id] = buckets[id] or {}
    table.insert(buckets[id], buf)
  end
  local nav, sections = {}, {}
  for _, g in ipairs(groups) do
    local bufs = buckets[g.id]
    if bufs then
      sections[#sections + 1] = { group = g, bufs = bufs }
      vim.list_extend(nav, bufs)
    end
  end
  return nav, sections
end

---@param g TablineGroup
---@return boolean
function M.show_pill(g)
  return M.enabled and g.pill
end

--- buffer 是否在收合的組裡（畫面上看不到；上一個／下一個、跳第 N 個會跳過，與 bufferline 相同）
---@param buf integer
---@return boolean
function M.is_hidden(buf)
  local g = by_id[M.group_of(buf)]
  return g ~= nil and M.show_pill(g) and g.hidden
end

---------------------------------------------------------------------------
-- 收合
---------------------------------------------------------------------------

---@param name string
---@return TablineGroup?
local function by_name(name)
  for _, g in ipairs(groups) do
    if g.name == name or g.display_name == name then
      return g
    end
  end
end

function M.toggle_hidden(name)
  local g = by_name(name)
  if g then
    g.hidden = not g.hidden
  end
end

--- 點擊標籤：依排序後的編號（priority 可能重複，不能用來找組）
---@param index integer
function M.toggle_hidden_by_index(index)
  local g = groups[index]
  if g then
    g.hidden = not g.hidden
  end
end

--- 進入 buffer 時（與 bufferline 的 handle_group_enter 相同）：
--- toggle_hidden_on_enter 展開目前的組；auto_close 的其他組收合
---@return boolean changed
function M.on_enter(buf)
  if not M.enabled or fn.getbufvar(buf, "&buflisted") ~= 1 then
    return false
  end
  local current = by_id[M.group_of(buf)]
  if not current then
    return false
  end
  local changed = false
  -- 未設定時預設自動展開
  if M.options.toggle_hidden_on_enter ~= false and current.hidden then
    current.hidden, changed = false, true
  end
  for _, g in ipairs(groups) do
    if g.auto_close and g.id ~= current.id and not g.hidden then
      g.hidden, changed = true, true
    end
  end
  return changed
end

--- 關閉整組（與 bufferline 的 BufferLineGroupClose 相同：強制刪除該組所有 buffer）
---@param name string
---@param order integer[]
function M.close(name, order)
  local g = by_name(name)
  if not g then
    return
  end
  for _, buf in ipairs(order) do
    if M.group_of(buf) == g.id and api.nvim_buf_is_valid(buf) then
      pcall(api.nvim_buf_delete, buf, { force = true })
    end
  end
  if g.id == PINNED_ID then
    pinned = {}
    M.persist_pinned()
  end
end

--- 指令補全：有 buffer 的組名
---@param order integer[]
function M.names(order)
  local seen, names = {}, {}
  for _, buf in ipairs(order) do
    local g = by_id[M.group_of(buf)]
    if g and not seen[g.id] then
      seen[g.id] = true
      names[#names + 1] = g.name
    end
  end
  return names
end

---------------------------------------------------------------------------
-- 釘選（vim.g.BufferlinePinnedBuffers：以 , 連接的完整路徑，與 bufferline 相同）
---------------------------------------------------------------------------

function M.persist_pinned()
  local paths = {}
  for buf in pairs(pinned) do
    if api.nvim_buf_is_valid(buf) then
      paths[#paths + 1] = api.nvim_buf_get_name(buf)
    end
  end
  vim.g[PINNED_KEY] = #paths == 0 and "" or table.concat(paths, ",")
end

function M.restore_pinned()
  local str = vim.g[PINNED_KEY]
  if type(str) ~= "string" or str == "" then
    return
  end
  pinned = {}
  for _, path in ipairs(vim.split(str, ",", { plain = true })) do
    local buf = fn.bufnr(path)
    if buf ~= -1 then
      pinned[buf] = true
    end
  end
end

function M.toggle_pin(buf)
  if pinned[buf] then
    pinned[buf] = nil
  else
    pinned[buf] = true
  end
  M.persist_pinned()
end

function M.forget(buf)
  group_of_cache[buf] = nil
  if pinned[buf] then
    pinned[buf] = nil
    M.persist_pinned()
  end
end

return M
