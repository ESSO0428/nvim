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
---@field hidden boolean 設定裡的預設收合狀態
---@field auto_close boolean?
---@field pill boolean 是否顯示標籤

---@type TablineGroup[] 依 priority 排序
local groups = {}
---@type table<string, TablineGroup>
local by_id = {}
---@type table<integer, string> buffer -> group id 快取
local group_of_cache = {}
---@type table<integer, boolean> 全部分頁共用的釘選（pin_per_tab 關閉時）
local shared_pinned = {}
---@type table<integer, table<integer, boolean>> 每個分頁的釘選快取（tabpage handle -> buffer set）
local tab_pinned_cache = {}
local pinned_set -- 定義在下方「釘選」一節

local COLLAPSED_KEY = "BufferlineCollapsedGroups"
---@type table<string, boolean>? 全部分頁共用的收合狀態（group id -> 是否收合）
local shared_collapsed = nil
---@type table<integer, table<string, boolean>> 每個分頁的收合狀態快取（tabpage handle -> set）
local tab_collapsed_cache = {}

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
  shared_collapsed, tab_collapsed_cache = nil, {}
  tab_pinned_cache = {}
  require("user.core.tabline.tabs").persist_collapsed = M.options.persist_collapsed == true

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
  if M.is_pinned(buf) then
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
  return g ~= nil and M.show_pill(g) and M.is_collapsed(g)
end

---------------------------------------------------------------------------
-- 收合狀態
--   collapse_per_tab = true：每個分頁各自一份，存在 t:tabline_data.collapsed_groups（新分頁用設定的預設值）
--   collapse_per_tab = false：全部分頁共用
--   persist_collapsed = true：存進 session（每個分頁一份時跟著 Tabline_session_data，
--     共用時存在 vim.g.BufferlineCollapsedGroups）
---------------------------------------------------------------------------

local function per_tab()
  return M.options.collapse_per_tab == true
end

local function persist()
  return M.options.persist_collapsed == true
end

local function defaults()
  local set = {}
  for _, g in ipairs(groups) do
    if g.hidden then
      set[g.id] = true
    end
  end
  return set
end

local function to_list(set)
  local list = {}
  for id, v in pairs(set) do
    if v then
      list[#list + 1] = id
    end
  end
  table.sort(list)
  return list
end

local function from_list(list)
  local set = {}
  for _, id in ipairs(type(list) == "table" and list or {}) do
    set[id] = true
  end
  return set
end

---@return table<string, boolean>
local function collapsed_set()
  if not per_tab() then
    shared_collapsed = shared_collapsed or defaults()
    return shared_collapsed
  end
  local tab = api.nvim_get_current_tabpage()
  local set = tab_collapsed_cache[tab]
  if not set then
    local data = require("user.core.tabline.tabs").data(fn.tabpagenr())
    set = data.collapsed_groups ~= nil and from_list(data.collapsed_groups) or defaults()
    tab_collapsed_cache[tab] = set
  end
  return set
end

---@param g TablineGroup
---@return boolean
function M.is_collapsed(g)
  return collapsed_set()[g.id] == true
end

---@param g TablineGroup
---@param value boolean
function M.set_collapsed(g, value)
  local set = collapsed_set()
  if (set[g.id] == true) == value then
    return
  end
  set[g.id] = value or nil
  local tabs = require("user.core.tabline.tabs")
  if per_tab() then
    local tabnr = fn.tabpagenr()
    local data = tabs.data(tabnr)
    data.collapsed_groups = to_list(set)
    fn.settabvar(tabnr, "tabline_data", data)
    if persist() then
      tabs.store_session_data()
    end
  elseif persist() then
    vim.g[COLLAPSED_KEY] = vim.json.encode(to_list(set))
  end
end

--- session 載入後（分頁資料已由 tabs.restore_session_data 還原）重新讀取收合狀態
function M.restore_collapsed()
  tab_collapsed_cache = {}
  shared_collapsed = nil
  if not per_tab() and persist() then
    local str = vim.g[COLLAPSED_KEY]
    if type(str) == "string" and str ~= "" then
      local ok, list = pcall(vim.json.decode, str)
      if ok then
        shared_collapsed = from_list(list)
      end
    end
  end
end

--- 分頁關閉後清掉它的快取（收合與釘選）
function M.forget_tab(tab)
  tab_collapsed_cache[tab] = nil
  tab_pinned_cache[tab] = nil
end

---@return integer[] 有快取的 tabpage handle
function M.cached_tabs()
  local tabs = {}
  for tab in pairs(tab_collapsed_cache) do
    tabs[tab] = true
  end
  for tab in pairs(tab_pinned_cache) do
    tabs[tab] = true
  end
  return vim.tbl_keys(tabs)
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
    M.set_collapsed(g, not M.is_collapsed(g))
  end
end

--- 點擊標籤：依排序後的編號（priority 可能重複，不能用來找組）
---@param index integer
function M.toggle_hidden_by_index(index)
  local g = groups[index]
  if g then
    M.set_collapsed(g, not M.is_collapsed(g))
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
  if M.options.toggle_hidden_on_enter ~= false and M.is_collapsed(current) then
    M.set_collapsed(current, false)
    changed = true
  end
  for _, g in ipairs(groups) do
    if g.auto_close and g.id ~= current.id and not M.is_collapsed(g) then
      M.set_collapsed(g, true)
      changed = true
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
    local set = pinned_set()
    for buf in pairs(set) do
      set[buf] = nil
    end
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
-- 釘選
--   pin_per_tab = false：全部分頁共用，存在 vim.g.BufferlinePinnedBuffers（以 , 連接的完整路徑，與 bufferline 相同）
--   pin_per_tab = true：每個分頁各自一份，存在 t:tabline_data.pinned（完整路徑清單，跟著
--     Tabline_session_data 存進 session）；新分頁沒有釘選
---------------------------------------------------------------------------

local function pin_per_tab()
  return M.options.pin_per_tab == true
end

local function paths_to_set(paths)
  local set = {}
  for _, path in ipairs(paths) do
    local buf = fn.bufnr(path)
    if buf ~= -1 then
      set[buf] = true
    end
  end
  return set
end

local function set_to_paths(set)
  local paths = {}
  for buf in pairs(set) do
    if api.nvim_buf_is_valid(buf) then
      paths[#paths + 1] = api.nvim_buf_get_name(buf)
    end
  end
  table.sort(paths)
  return paths
end

---@return table<integer, boolean>
pinned_set = function()
  if not pin_per_tab() then
    return shared_pinned
  end
  local tab = api.nvim_get_current_tabpage()
  local set = tab_pinned_cache[tab]
  if not set then
    local data = require("user.core.tabline.tabs").data(fn.tabpagenr())
    set = paths_to_set(type(data.pinned) == "table" and data.pinned or {})
    tab_pinned_cache[tab] = set
  end
  return set
end

---@param buf integer
---@return boolean
function M.is_pinned(buf)
  return pinned_set()[buf] == true
end

--- 把目前的釘選寫回存放處（共用：vim.g；每個分頁一份：目前分頁的 t:tabline_data 與 session 資料）
function M.persist_pinned()
  if not pin_per_tab() then
    local paths = set_to_paths(shared_pinned)
    vim.g[PINNED_KEY] = #paths == 0 and "" or table.concat(paths, ",")
    return
  end
  local tabs = require("user.core.tabline.tabs")
  local tabnr = fn.tabpagenr()
  local data = tabs.data(tabnr)
  data.pinned = set_to_paths(pinned_set())
  fn.settabvar(tabnr, "tabline_data", data)
  tabs.store_session_data()
end

--- 啟動或 session 載入後重新讀取釘選（每個分頁一份時，分頁資料由 tabs.restore_session_data 還原後再延後讀取）
function M.restore_pinned()
  tab_pinned_cache = {}
  if pin_per_tab() then
    return
  end
  local str = vim.g[PINNED_KEY]
  if type(str) ~= "string" or str == "" then
    return
  end
  shared_pinned = paths_to_set(vim.split(str, ",", { plain = true }))
end

function M.toggle_pin(buf)
  local set = pinned_set()
  set[buf] = not set[buf] or nil
  M.persist_pinned()
end

--- buffer 被 wipeout：從釘選移除（每個分頁一份時，所有分頁存的路徑都移除，
--- 之後再開同一個檔案不會又出現在釘選裡）
function M.forget(buf)
  group_of_cache[buf] = nil
  if not pin_per_tab() then
    if shared_pinned[buf] then
      shared_pinned[buf] = nil
      M.persist_pinned()
    end
    return
  end
  for _, set in pairs(tab_pinned_cache) do
    set[buf] = nil
  end
  local path = api.nvim_buf_get_name(buf)
  local tabs = require("user.core.tabline.tabs")
  local changed = false
  for tabnr = 1, fn.tabpagenr("$") do
    local data = tabs.data(tabnr)
    if type(data.pinned) == "table" and vim.tbl_contains(data.pinned, path) then
      data.pinned = vim.tbl_filter(function(p)
        return p ~= path
      end, data.pinned)
      fn.settabvar(tabnr, "tabline_data", data)
      changed = true
    end
  end
  if changed then
    tabs.store_session_data()
  end
end

return M
