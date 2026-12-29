-- buffer 列表的顯示。版面與 bufferline.nvim（separator_style = "thin"）相同：
--   [指示條][左留白][圖示 ][同名前綴][名稱 ][右留白][修改標記或關閉按鈕 ]  分隔
-- 效能：每個 buffer 的片段依（狀態、是否修改、前綴）快取，只在名稱或清單變動時重算；
-- 組合時從目前 buffer 往兩側展開，放滿就停，不處理畫面外的 buffer。
local M = {}

local api, fn = vim.api, vim.fn
local state = require("user.tabline.state")
local highlights = require("user.tabline.highlights")

M.options = {
  tab_size = 18,
  max_name_length = 18,
  max_prefix_length = 15,
  indicator_icon = "▎",
  modified_icon = "",
  close_icon = "󰅖",
  left_trunc_marker = "",
  right_trunc_marker = "",
  separator = { focused = "▏", unfocused = "▕" },
  close_command = "ForceBufferLineKill %d",
  right_mouse_command = "vert sbuffer %d",
  left_mouse_command = "buffer %d",
}

local strwidth = api.nvim_strwidth

---@class TablineEntry
---@field path string
---@field name string 顯示名稱（未截斷）
---@field prefix string 同名檔案的上層目錄前綴
---@field icon string
---@field icon_hl string?
---@field cache table<string, {str: string, width: integer}>

---@type table<integer, TablineEntry>
local entries = {}
local duplicates_dirty = true

local function display_name(path)
  local tail = fn.fnamemodify(path, ":t")
  if tail == "" then
    return "[No Name]"
  end
  -- 與 builtin/bufferline.lua 的 name_formatter 相同：.md 不顯示副檔名
  if tail:match("%.md") then
    return fn.fnamemodify(path, ":t:r")
  end
  return tail
end

local function get_icon(path)
  local ok, devicons = pcall(require, "nvim-web-devicons")
  if not ok then
    return "", nil
  end
  local tail = fn.fnamemodify(path, ":t")
  local icon, hl = devicons.get_icon(tail, fn.fnamemodify(path, ":e"), { default = true })
  return icon or "", hl
end

---@return TablineEntry
local function entry(buf)
  local e = entries[buf]
  if not e then
    local path = api.nvim_buf_get_name(buf)
    local icon, icon_hl = get_icon(path)
    e = { path = path, name = display_name(path), prefix = "", icon = icon, icon_hl = icon_hl, cache = {} }
    entries[buf] = e
    duplicates_dirty = true
  end
  return e
end

--- buffer 改名、改 filetype 時清掉它的快取
function M.invalidate(buf)
  if entries[buf] then
    entries[buf] = nil
    duplicates_dirty = true
  end
end

--- 清單變動（新增、刪除 buffer）時重新判斷同名
function M.mark_duplicates_dirty()
  duplicates_dirty = true
end

--- 全部清掉（ColorScheme 後重建 devicon highlight 名稱等）
function M.invalidate_all()
  entries = {}
  duplicates_dirty = true
end

-- 同名檔案加上足以區分的上層目錄，例如 a/util.py、b/util.py
local function update_duplicates(order)
  if not duplicates_dirty then
    return
  end
  duplicates_dirty = false

  local by_name = {}
  for _, buf in ipairs(order) do
    local e = entry(buf)
    -- 未命名 buffer 不加前綴（與 bufferline 相同）
    local key = e.path ~= "" and e.name or ("\0" .. buf)
    by_name[key] = by_name[key] or {}
    table.insert(by_name[key], buf)
  end

  for _, bufs in pairs(by_name) do
    if #bufs == 1 then
      local e = entries[bufs[1]]
      if e.prefix ~= "" then
        e.prefix, e.cache = "", {}
      end
    else
      local parts = {}
      for _, buf in ipairs(bufs) do
        parts[buf] = vim.split(fn.fnamemodify(entries[buf].path, ":h"), "/", { plain = true })
      end
      for _, buf in ipairs(bufs) do
        local mine = parts[buf]
        local depth = 1
        -- 找到與其他同名檔案都不同的最短上層目錄深度
        while depth < #mine do
          local unique = true
          for _, other in ipairs(bufs) do
            if other ~= buf then
              local theirs = parts[other]
              local a = table.concat(mine, "/", #mine - depth + 1, #mine)
              local b = table.concat(theirs, "/", math.max(#theirs - depth + 1, 1), #theirs)
              if a == b then
                unique = false
                break
              end
            end
          end
          if unique then
            break
          end
          depth = depth + 1
        end
        local prefix = table.concat(mine, "/", math.max(#mine - depth + 1, 1), #mine) .. "/"
        if strwidth(prefix) > M.options.max_prefix_length then
          prefix = "…" .. fn.strcharpart(prefix, fn.strchars(prefix) - M.options.max_prefix_length + 1)
        end
        local e = entries[buf]
        if e.prefix ~= prefix then
          e.prefix, e.cache = prefix, {}
        end
      end
    end
  end
end

-- 與 bufferline 的 truncate_name 相同：先試著去掉副檔名，否則直接截斷加 …
local function truncate_name(name, limit)
  if strwidth(name) <= limit then
    return name
  end
  local ext = fn.fnamemodify(name, ":e")
  if ext ~= "" and ext:match("^%w+$") then
    local truncated = name:gsub("%." .. ext, "", 1)
    if strwidth(truncated) < limit then
      return truncated .. "…"
    end
  end
  return fn.strcharpart(name, 0, limit - 1) .. "…"
end

local function hl(name)
  return "%#" .. name .. "#"
end

local STATE_HL = {
  Selected = { buffer = "BufferLineBufferSelected", indicator = "BufferLineIndicatorSelected" },
  Visible = { buffer = "BufferLineBufferVisible", indicator = "BufferLineIndicatorVisible" },
  [""] = { buffer = "BufferLineBackground", indicator = "BufferLineBackground" },
}

---@param buf integer
---@param st string "Selected" | "Visible" | ""
---@param modified boolean
---@param group_icon string? 組的圖示（例如釘選的 📌、Tests 的 ），顯示在名稱前
---@return string str, integer width
local function render_entry(buf, st, modified, group_icon)
  local e = entry(buf)
  local key = st .. (modified and "+" or "-") .. (group_icon or "")
  local cached = e.cache[key]
  if cached then
    return cached.str, cached.width
  end

  local o = M.options
  local buffer_hl = STATE_HL[st].buffer
  local name = truncate_name(e.name, o.max_name_length):gsub("%%", "%%%%")
  local prefix = e.prefix:gsub("%%", "%%%%")
  local suffix = modified and o.modified_icon or o.close_icon

  -- 與 bufferline 相同：依名稱寬度補留白到 tab_size（圖示後的空白、組的圖示不計入）
  local name_size = strwidth(e.prefix) + strwidth(truncate_name(e.name, o.max_name_length)) + 1
    + strwidth(e.icon) + strwidth(suffix)
  local pad = math.max(math.floor((o.tab_size - name_size) / 2), 0)
  local space = string.rep(" ", pad)

  local click = "%" .. buf .. "@v:lua.UserTabline.click@"
  local parts = {
    click,
    hl(STATE_HL[st].indicator), st == "Selected" and o.indicator_icon or " ",
    hl(buffer_hl), space,
  }
  local extra = 0
  if e.icon ~= "" then
    parts[#parts + 1] = hl(e.icon_hl and highlights.devicon(e.icon_hl, st) or buffer_hl) .. e.icon .. " "
    extra = extra + 1
  end
  if group_icon and group_icon ~= "" then
    parts[#parts + 1] = hl(buffer_hl) .. group_icon .. " "
    extra = extra + strwidth(group_icon) + 1
  end
  if prefix ~= "" then
    parts[#parts + 1] = hl("BufferLineDuplicate" .. st) .. prefix
  end
  parts[#parts + 1] = hl(buffer_hl) .. name .. " " .. space
  if modified then
    parts[#parts + 1] = hl("BufferLineModified" .. st) .. o.modified_icon .. " "
  else
    parts[#parts + 1] = "%X%" .. buf .. "@v:lua.UserTabline.close@" .. hl("BufferLineCloseButton" .. st)
      .. o.close_icon .. "%X" .. click .. " "
  end
  parts[#parts + 1] = "%X"

  local str = table.concat(parts)
  -- 指示條 1 + 左右留白 + 名稱區 + 圖示後的空白與組的圖示 + 結尾空白 1
  local width = 1 + pad * 2 + name_size + extra + 1
  e.cache[key] = { str = str, width = width }
  return str, width
end

local function trunc_marker(icon, count)
  if count <= 0 then
    return "", 0
  end
  local text = " " .. count .. " "
  return hl("BufferLineFill") .. text .. icon .. " ", strwidth(text) + strwidth(icon) + 1
end

-- 分組標籤：" █名稱█ "（收合時加 "(n)"），點擊切換收合；組結尾補一格空白
local function group_start(g, count)
  local collapsed = require("user.tabline.groups").is_collapsed(g)
  local label = g.display_name .. (collapsed and ("(" .. count .. ")") or "")
  local str = hl("BufferLineFill") .. " " .. "%" .. g.index .. "@v:lua.UserTabline.group@"
    .. hl("BufferLineGroupSeparator") .. "█" .. hl("BufferLineGroupLabel") .. label:gsub("%%", "%%%%")
    .. hl("BufferLineGroupSeparator") .. "█" .. "%X" .. hl("BufferLineFill") .. " "
  return { str = str, width = strwidth(label) + 4 }
end

local GROUP_END = { str = "%#BufferLineFill# ", width = 1 }

--- 組合 buffer 列表
---@param available integer 可用寬度
---@return string str, integer width 實際使用的寬度
function M.buffers(available)
  local groups = require("user.tabline.groups")
  local order = state.get()
  if #order == 0 then
    return hl("BufferLineFill"), 0
  end
  update_duplicates(order)

  local current = api.nvim_get_current_buf()
  local visible = {}
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    if api.nvim_win_get_config(win).relative == "" then
      visible[api.nvim_win_get_buf(win)] = true
    end
  end

  -- 項目清單：buffer 與分組標籤（收合的組只放標籤）
  local items, cur = {}, nil
  local _, sections = groups.arrange(order)
  for _, section in ipairs(sections) do
    local g = section.group
    local pill = groups.show_pill(g)
    local pill_index
    if pill then
      items[#items + 1] = group_start(g, #section.bufs)
      pill_index = #items
    end
    if not (pill and groups.is_collapsed(g)) then
      for _, buf in ipairs(section.bufs) do
        items[#items + 1] = { buf = buf, group_icon = g.icon, pill_index = pill_index }
        if buf == current then
          cur = #items
        end
      end
    end
    if pill then
      items[#items + 1] = GROUP_END
    end
  end

  local n = #items
  local function resolve(i)
    local it = items[i]
    if it.buf and not it.str then
      local buf = it.buf
      local st = buf == current and "Selected" or visible[buf] and "Visible" or ""
      it.str, it.width = render_entry(buf, st, fn.getbufvar(buf, "&modified") == 1, it.group_icon)
      it.focused = st ~= ""
    end
    return it
  end
  -- 項目後面的分隔符號：只在同一組的兩個 buffer 之間
  local function sep_width(i)
    return (items[i].buf and items[i + 1] and items[i + 1].buf) and 1 or 0
  end

  cur = cur or 1
  -- 預留截斷標記的寬度（數字最多到三位數）
  local marker_room = 2 * (strwidth(M.options.left_trunc_marker) + 6)

  -- 從目前 buffer 往兩側展開，左右輪流，放滿就停
  local function layout(room_total)
    local first, last = cur, cur
    local used = resolve(cur).width
    local grow_left = true
    while first > 1 or last < n do
      local progressed = false
      for _ = 1, 2 do
        if grow_left and first > 1 then
          local w = resolve(first - 1).width + sep_width(first - 1)
          local room = (first - 1 > 1 or last < n) and marker_room or 0
          if used + w + room <= room_total then
            first, used, progressed = first - 1, used + w, true
          end
        elseif not grow_left and last < n then
          local w = resolve(last + 1).width + sep_width(last)
          local room = (first > 1 or last + 1 < n) and marker_room or 0
          if used + w + room <= room_total then
            last, used, progressed = last + 1, used + w, true
          end
        end
        grow_left = not grow_left
      end
      if not progressed then
        break
      end
    end
    return first, last
  end

  local first, last = layout(available)

  -- 固定標籤（groups.options.sticky_label）：最左邊看得到的那一組，標籤被捲出畫面時固定顯示在最左邊，
  -- 隨時看得到是哪一組，也能直接點擊收合（目前所在組的標籤被捲走時，最左邊就是目前的組）
  local sticky
  if (groups.options or {}).sticky_label then
    local pill_index = items[first].pill_index
    if pill_index and pill_index < first then
      sticky = items[pill_index]
      first, last = layout(available - sticky.width)
      -- 扣掉寬度後最左邊可能換成另一組
      local again = items[first].pill_index
      if again ~= pill_index then
        sticky = (again and again < first) and items[again] or nil
      end
    end
  end

  -- 截斷標記只計算被藏起來的 buffer（不含分組標籤）
  local function count_bufs(from, to)
    local c = 0
    for i = from, to do
      if items[i].buf then
        c = c + 1
      end
    end
    return c
  end

  local parts = {}
  local width = 0
  if sticky then
    parts[#parts + 1] = sticky.str
    width = sticky.width
  end
  local left_marker, left_width = trunc_marker(M.options.left_trunc_marker, count_bufs(1, first - 1))
  parts[#parts + 1] = left_marker
  width = width + left_width
  for i = first, last do
    local it = resolve(i)
    parts[#parts + 1] = it.str
    width = width + it.width
    if i < last and sep_width(i) == 1 then
      parts[#parts + 1] = hl("BufferLineSeparator")
        .. (it.focused and M.options.separator.focused or M.options.separator.unfocused)
      width = width + 1
    end
  end
  local right_marker, right_width = trunc_marker(M.options.right_trunc_marker, count_bufs(last + 1, n))
  parts[#parts + 1] = right_marker
  parts[#parts + 1] = hl("BufferLineFill")
  return table.concat(parts), width + right_width
end

return M
