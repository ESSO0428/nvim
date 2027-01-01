-- 右側分頁區。顯示與 tabline.nvim 相同（powerline 分隔、目前分頁用 tabline_a、其他用 tabline_b）。
-- 分頁名稱存在 t:tabline_data.name，並同步到 vim.g.Tabline_session_data（JSON），
-- 與 tabline.nvim 格式相同，telescope-tabs 與 user/tabpage.lua 直接讀取。
-- 與 tabline.nvim 不同：session 資料只在分頁變動時寫入，不是每次重畫都寫。
local M = {}

local fn = vim.fn

local SECTION_RIGHT = "\u{e0b2}" --
local COMPONENT_RIGHT = "\u{e0b3}" --

-- 新分頁命名：與 tabline.nvim 相同，用目前最大的數字名稱 + 1，確保不重複
local function ensure_data(tabnr)
  local data = fn.gettabvar(tabnr, "tabline_data")
  if data ~= "" and type(data) == "table" and data.name then
    return data
  end
  local min = tabnr
  for i = 1, fn.tabpagenr("$") do
    local other = fn.gettabvar(i, "tabline_data")
    if type(other) == "table" then
      local n = tonumber(other.name)
      if n and min <= n then
        min = n + 1
      end
    end
  end
  data = { name = tostring(min), show_all_buffers = true, allowed_buffers = {} }
  fn.settabvar(tabnr, "tabline_data", data)
  return data
end

--- 分頁資料（t:tabline_data），沒有就建立預設名稱
M.data = ensure_data

--- 分頁資料要不要帶分組收合狀態（collapsed_groups）存進 session，由 groups.lua 依 persist_collapsed 設定
M.persist_collapsed = false

local cached = nil -- { str, width, signature }

function M.invalidate()
  cached = nil
end

--- 分頁的排列：每個分頁的 handle 順序、目前分頁、視窗寬度。
--- :tabmove 沒有對應的 autocmd，用這個判斷快取是否過期、session 資料是否要更新
---@return string
function M.signature()
  local handles = {}
  for i, tab in ipairs(vim.api.nvim_list_tabpages()) do
    handles[i] = tab
  end
  return table.concat(handles, ",") .. "|" .. vim.api.nvim_get_current_tabpage() .. "|" .. vim.o.columns
end

-- 上一次寫入 session 資料時的分頁順序（只比 handle 順序，不含目前分頁與寬度）
local stored_order = nil

local function tab_order()
  local handles = {}
  for i, tab in ipairs(vim.api.nvim_list_tabpages()) do
    handles[i] = tab
  end
  return table.concat(handles, ",")
end

--- 分頁排列與上次畫的不同（例如 :tabmove 之後）時回傳 true；順序變了也更新 session 資料
---@return boolean
function M.check_changed()
  local changed = cached ~= nil and cached.signature ~= M.signature()
  if changed then
    cached = nil
  end
  if stored_order ~= nil and stored_order ~= tab_order() then
    M.store_session_data()
  end
  return changed
end

--- 把所有分頁資料寫進 vim.g.Tabline_session_data（分頁變動、session 存檔前呼叫）
function M.store_session_data()
  -- session 檔讀取期間（g:SessionLoad = 1），檔案會先設定 g:Tabline_session_data 再用 tabnew 建分頁；
  -- 這時新分頁還沒有名稱，寫入會用預設數字蓋掉 session 裡的名稱
  if vim.g.SessionLoad == 1 then
    return
  end
  local data = {}
  for i = 1, fn.tabpagenr("$") do
    local d = ensure_data(i)
    if not M.persist_collapsed and d.collapsed_groups ~= nil then
      d = vim.deepcopy(d)
      d.collapsed_groups = nil
    end
    data[i] = d
  end
  vim.g.Tabline_session_data = fn.json_encode(data)
  stored_order = tab_order()
end

--- session 載入後，把 vim.g.Tabline_session_data 還原到各分頁的 t:tabline_data
function M.restore_session_data()
  local str = vim.g.Tabline_session_data
  if type(str) ~= "string" or str == "" then
    return
  end
  local ok, data = pcall(fn.json_decode, str)
  if not ok or type(data) ~= "table" then
    return
  end
  for i, d in ipairs(data) do
    if i <= fn.tabpagenr("$") and type(d) == "table" then
      fn.settabvar(i, "tabline_data", d)
    end
  end
  M.invalidate()
end

function M.rename(name)
  local tabnr = fn.tabpagenr()
  local data = ensure_data(tabnr)
  data.name = name
  fn.settabvar(tabnr, "tabline_data", data)
  M.invalidate()
  M.store_session_data()
end

---@return string str, integer width
function M.render()
  local signature = M.signature()
  if cached and cached.signature == signature then
    return cached.str, cached.width
  end

  local count = fn.tabpagenr("$")
  local current = fn.tabpagenr()
  local max_length = math.floor(vim.o.columns / 3)

  local tabs = {}
  for i = 1, count do
    tabs[i] = { tabnr = i, name = ensure_data(i).name .. " " }
  end
  tabs[1].first = true
  tabs[current].current = true
  if tabs[current + 1] then
    tabs[current + 1].aftercurrent = true
  end

  local function separator(t)
    if t.current and t.first then
      return "%#tabline_a_to_c#" .. SECTION_RIGHT
    elseif t.first then
      return "%#tabline_b_to_c#" .. SECTION_RIGHT
    elseif t.aftercurrent then
      return "%#tabline_b_to_a#" .. SECTION_RIGHT
    elseif t.current then
      return "%#tabline_a_to_b#" .. SECTION_RIGHT
    end
    return "%#tabline_a_to_b#" .. COMPONENT_RIGHT
  end

  -- 分隔符號也算進分頁的點擊範圍：點它等於點那個分頁
  local function render_tab(t)
    local name = t.name:gsub("%%", "%%%%")
    return "%" .. t.tabnr .. "@v:lua.UserTabline.tab@" .. separator(t)
      .. (t.current and "%#tabline_a_normal#" or "%#tabline_b_normal#") .. " " .. name .. "%T"
  end
  local function tab_width(t)
    return vim.api.nvim_strwidth(SECTION_RIGHT) + vim.api.nvim_strwidth(" " .. t.name)
  end
  -- 畫面上由左到右的每一段：{ tabnr = 分頁編號（"..." 為 nil）, width = 寬度 }，拖曳時用來找滑鼠下的分頁
  local pieces = { { tabnr = current, width = tab_width(tabs[current]) } }

  local function len(t)
    return fn.strchars(" " .. t.name) + 1
  end

  -- 與 tabline.nvim 的 format_tabs 相同：從目前分頁往兩側展開，最多佔畫面寬度的 1/3
  local line = render_tab(tabs[current])
  local total = len(tabs[current])
  local i, before, after = 0, nil, nil
  while true do
    i = i + 1
    before, after = tabs[current - i], tabs[current + i]
    if not before and not after then
      break
    end
    if before then
      total = total + len(before)
    end
    if after then
      total = total + len(after)
    end
    if total > max_length then
      break
    end
    if before then
      line = render_tab(before) .. line
      table.insert(pieces, 1, { tabnr = before.tabnr, width = tab_width(before) })
    end
    if after then
      line = line .. render_tab(after)
      pieces[#pieces + 1] = { tabnr = after.tabnr, width = tab_width(after) }
    end
  end
  local more_width = vim.api.nvim_strwidth(SECTION_RIGHT .. "...")
  if total > max_length then
    if before then
      line = "%#tabline_b_to_c#" .. SECTION_RIGHT .. "%#tabline_b_normal#..." .. line
      table.insert(pieces, 1, { width = more_width })
    end
    if after and i == 1 then
      line = line .. "%#tabline_b_to_a#" .. SECTION_RIGHT .. "%#tabline_b_normal#..."
      pieces[#pieces + 1] = { width = more_width }
    elseif after then
      line = line .. "%#tabline_a_to_b#" .. COMPONENT_RIGHT .. "%#tabline_b_normal#..."
      pieces[#pieces + 1] = { width = more_width }
    end
  end

  -- 不加 tabline.nvim 原本的 %999X：那會讓第一個分隔符號變成「關閉目前分頁」的點擊區，點一下就關掉分頁
  local str = "%#TabLineFill#" .. line
  local width = vim.api.nvim_eval_statusline(str, { use_tabline = true }).width
  cached = { str = str, width = width, signature = signature, pieces = pieces }
  return str, width
end

--- 滑鼠所在欄位（1 起算，與 getmousepos().screencol 相同）下的分頁編號；不在分頁名稱上回傳 nil。
--- 分頁區固定畫在整行最右邊
---@param screencol integer
---@return integer?
function M.tab_at(screencol)
  if not cached or not cached.pieces or cached.signature ~= M.signature() then
    M.render() -- 切換、新增、移動分頁後快取可能過期，還沒重畫前先重算
  end
  if not cached or not cached.pieces then
    return nil
  end
  local col = screencol - (vim.o.columns - cached.width)
  if col < 1 then
    return nil
  end
  for _, piece in ipairs(cached.pieces) do
    if col <= piece.width then
      return piece.tabnr
    end
    col = col - piece.width
  end
  return nil
end

return M
