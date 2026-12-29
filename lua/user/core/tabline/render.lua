-- buffer 列表的顯示。版面與 bufferline.nvim（separator_style = "thin"）相同：
--   [指示條][左留白][圖示 ][同名前綴][名稱 ][右留白][修改標記或關閉按鈕 ]  分隔
-- 效能：每個 buffer 的片段依（狀態、是否修改、前綴）快取，只在名稱或清單變動時重算；
-- 組合時從目前 buffer 往兩側展開，放滿就停，不處理畫面外的 buffer。
local M = {}

local api, fn = vim.api, vim.fn
local state = require("user.core.tabline.state")
local highlights = require("user.core.tabline.highlights")
local diagnostics = require("user.core.tabline.diagnostics")
local missing = require("user.core.tabline.missing")

-- 圖示、尺寸、滑鼠指令一律讀 Nvim.builtin.bufferline.options（lua/user/builtin/bufferline.lua），
-- 與 bufferline.nvim 共用同一份設定；這裡的值只在該設定缺少時使用
local defaults = {
  tab_size = 18,
  max_name_length = 18,
  max_prefix_length = 15,
  close_command = "bdelete! %d",
  right_mouse_command = "vert sbuffer %d",
  left_mouse_command = "buffer %d",
}

M.options = {}

--- 從 Nvim.builtin.bufferline.options 讀取設定（setup 時呼叫）
function M.load_options()
  local o = vim.tbl_get(Nvim or {}, "builtin", "bufferline", "options") or {}
  local function pick(key)
    if o[key] ~= nil then
      return o[key]
    end
    return defaults[key]
  end
  M.options = {
    tab_size = pick("tab_size"),
    max_name_length = pick("max_name_length"),
    max_prefix_length = pick("max_prefix_length"),
    indicator_icon = vim.tbl_get(o, "indicator", "icon") or "▎",
    modified_icon = o.modified_icon or "●",
    close_icon = o.buffer_close_icon or "x",
    left_trunc_marker = o.left_trunc_marker or "<",
    right_trunc_marker = o.right_trunc_marker or ">",
    -- separator_style = "thin"（bufferline 的 thin 樣式字元）
    separator = { focused = "▏", unfocused = "▕" },
    close_command = pick("close_command"),
    right_mouse_command = pick("right_mouse_command"),
    left_mouse_command = pick("left_mouse_command"),
    -- 點截斷標記捲到盡頭時接回另一端（只有 lualine 版 tabline 支援，未設定時關閉）
    scroll_wrap = o.scroll_wrap == true,
    -- 釘選的 buffer 固定在 buffer 區塊最左邊，不隨捲動、切換 buffer 移動；放不下時才回到一般排列
    -- （只有 lualine 版 tabline 支援，未設定時關閉）
    pinned_fixed = o.pinned_fixed == true,
    -- 截斷標記的位置："edge"（buffer 區塊最左、最右，預設）/ "center"（畫面正中央，jumplist 按鈕的外側）
    trunc_marker_position = o.trunc_marker_position == "center" and "center" or "edge",
  }
end
M.load_options()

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
        -- Windows 的路徑可能用 \，兩種分隔都切
        parts[buf] = vim.split(fn.fnamemodify(entries[buf].path, ":h"), "[/\\]")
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
  local diag = diagnostics.get(buf)
  local gone = missing.is_missing(buf)
  local key = st .. (modified and "+" or "-") .. (gone and "!" or "") .. (group_icon or "")
    .. (diag and (diag.level .. diag.text) or "")
  local cached = e.cache[key]
  if cached then
    return cached.str, cached.width
  end

  local o = M.options
  local buffer_hl = STATE_HL[st].buffer
  -- 有診斷時名稱（與組的圖示）改用最嚴重等級的顏色，數量用該等級的 Diagnostic 顏色（與 bufferline 相同）
  local level = diag and diagnostics.HL_LEVEL[diag.level] or nil
  local name_hl = (level and diag.level ~= "other") and ("BufferLine" .. level .. st) or buffer_hl
  -- 檔案不存在：名稱用刪除線（優先於診斷的顏色）
  if gone then
    name_hl = "BufferLineMissing" .. st
  end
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
    parts[#parts + 1] = hl(name_hl) .. group_icon .. " "
    extra = extra + strwidth(group_icon) + 1
  end
  if prefix ~= "" then
    parts[#parts + 1] = hl("BufferLineDuplicate" .. st) .. prefix
  end
  parts[#parts + 1] = hl(name_hl) .. name .. hl(buffer_hl) .. " "
  if diag and diag.text ~= "" then
    local diag_hl = diag.level == "other" and ("BufferLineDiagnostic" .. st) or ("BufferLine" .. level .. "Diagnostic" .. st)
    parts[#parts + 1] = hl(diag_hl) .. diag.text:gsub("%%", "%%%%") .. hl(buffer_hl) .. " "
    extra = extra + strwidth(diag.text) + 1
  end
  parts[#parts + 1] = space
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

-- 截斷標記：固定在 buffer 區塊的最左、最右，一直顯示，寬度固定（數字保留三位數），
-- 避免點太快時誤點到分組標籤或 buffer。沒有藏起來的 buffer 時不顯示數字。
-- 點擊往該方向捲動（direction：0 = 左、1 = 右）
local function marker_width(icon)
  return 6 + strwidth(icon) -- " " + 三位數 + " " + 圖示 + " "
end

-- 左右鏡像：左 = " 數字 圖示 "、右 = " 圖示 數字 "，數字都在外側，圖示離外側與離 buffer 的距離兩邊相同
local function trunc_marker(icon, count, direction)
  local num = count > 0 and tostring(count) or ""
  local text = direction == 0 and (" %3s %s "):format(num, icon) or (" %s %-3s "):format(icon, num)
  local str = hl("BufferLineTruncMarker") .. "%" .. direction .. "@v:lua.UserTabline.scroll@" .. text .. "%X"
  return str, marker_width(icon)
end

---------------------------------------------------------------------------
-- 捲動（點截斷標記）：只改變顯示範圍，不切換 buffer；切換 buffer 時回到以目前 buffer 為中心
---------------------------------------------------------------------------

---@type {mode: "start"|"end", key: any}?
local view = nil
-- 上一次畫面左右兩側第一個被藏起來的項目（捲動時從這裡開始排），以及整個清單的頭尾
local edge = { left = nil, right = nil, first = nil, last = nil }

function M.reset_view()
  view = nil
end

--- 捲到盡頭時，scroll_wrap 開啟就接回另一端（與 <C-l> / <C-j> 的循環相同）
---@param direction integer 0 = 往左、1 = 往右
function M.scroll(direction)
  if direction == 0 then
    if edge.left ~= nil then
      view = { mode = "end", key = edge.left }
    elseif M.options.scroll_wrap and edge.last ~= nil then
      view = { mode = "end", key = edge.last }
    end
  else
    if edge.right ~= nil then
      view = { mode = "start", key = edge.right }
    elseif M.options.scroll_wrap and edge.first ~= nil then
      view = { mode = "start", key = edge.first }
    end
  end
end

-- 分組標籤的左右端：與 bufferline 的 separator.pill 相同（半圓 + █，組成圓角膠囊形狀）。
-- 用 \u 跳脫寫法，避免 Powerline 私有區字元在編輯時遺失
local PILL_LEFT = "\u{e0b6}█"
local PILL_RIGHT = "█\u{e0b4}"

-- 分組標籤：" 名稱 "（收合時加 "(n)"），點擊切換收合；組結尾補一格空白。
-- active：目前 buffer 藏在這個收合的組裡，標籤改用選中的顏色
local function group_start(g, count, active)
  local collapsed = require("user.core.tabline.groups").is_collapsed(g)
  local label = g.display_name .. (collapsed and ("(" .. count .. ")") or "")
  local suffix = active and "Selected" or ""
  local sep_hl = hl("BufferLineGroupSeparator" .. suffix)
  local str = hl("BufferLineFill") .. " " .. "%" .. g.index .. "@v:lua.UserTabline.group@"
    .. sep_hl .. PILL_LEFT .. hl("BufferLineGroupLabel" .. suffix) .. label:gsub("%%", "%%%%")
    .. sep_hl .. PILL_RIGHT .. "%X" .. hl("BufferLineFill") .. " "
  return { str = str, width = strwidth(label) + strwidth(PILL_LEFT) + strwidth(PILL_RIGHT) + 2, key = "group:" .. g.id }
end

local function group_end(g)
  return { str = "%#BufferLineFill# ", width = 1, key = "end:" .. g.id }
end

--- 組合 buffer 列表
---@class TablineExtra
---@field str string
---@field width integer

---@param available integer 可用寬度
---@param extras {left: TablineExtra?, right: TablineExtra?, center: TablineExtra?, anchor: integer?}? 額外區塊（jumplist 按鈕）：
---  left 放在左標記之前、right 放在右標記之後、center 置中在 anchor（畫面中心點在 buffer 區塊中的欄位），
---  buffer 排在它的兩側。trunc_marker_position = "center" 時，截斷標記也放到中央那一組的外側。
---@return string str, integer width 實際使用的寬度
function M.buffers(available, extras)
  extras = extras or {}
  local groups = require("user.core.tabline.groups")
  local order = state.visible()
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
    local collapsed = pill and groups.is_collapsed(g)
    -- 目前 buffer 在收合的組裡：以該組標籤為中心（畫面仍跟著目前 buffer 移動），標籤改用選中的顏色
    local holds_current = collapsed and not cur and vim.tbl_contains(section.bufs, current)
    if pill then
      items[#items + 1] = group_start(g, #section.bufs, holds_current)
      pill_index = #items
    end
    if collapsed then
      if holds_current then
        cur = pill_index
      end
    else
      for _, buf in ipairs(section.bufs) do
        items[#items + 1] = { buf = buf, key = buf, group_icon = g.icon, pill_index = pill_index, pinned = g.id == "pinned" }
        if buf == current then
          cur = #items
        end
      end
    end
    if pill then
      items[#items + 1] = group_end(g)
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

  -- 兩側截斷標記一直顯示、寬度固定
  local marker_left_w = marker_width(M.options.left_trunc_marker)
  local marker_right_w = marker_width(M.options.right_trunc_marker)
  local markers_center = M.options.trunc_marker_position == "center"

  -- 固定釘選（pinned_fixed）：釘選組永遠排在最前面，把開頭連續的釘選 buffer 移出捲動範圍，
  -- 併到左側區塊（jumplist 左側按鈕之後、左截斷標記之前）
  if M.options.pinned_fixed and n > 0 and items[1].pinned then
    local k = 0
    while items[k + 1] and items[k + 1].pinned do
      k = k + 1
    end
    if k < n then
      local parts, width = {}, 0
      for i = 1, k do
        local it = resolve(i)
        parts[#parts + 1] = it.str
        width = width + it.width
      end
      -- 固定區與後面的 buffer 之間一律放一條分隔線
      for i = 1, k do
        local it = items[i]
        if i < k then
          parts[i] = parts[i] .. hl("BufferLineSeparator") .. (it.focused and M.options.separator.focused or M.options.separator.unfocused)
        else
          parts[i] = parts[i] .. hl("BufferLineSeparator") .. M.options.separator.unfocused
        end
        width = width + 1
      end
      -- 放不下才回到一般排列：固定區之外至少要放得下目前 buffer（目前 buffer 被釘選時看第一個未釘選的項目）
      local anchor = (cur and cur > k) and cur or k + 1
      local reserved = resolve(anchor).width + (extras.left and extras.left.width or 0)
        + (extras.right and extras.right.width or 0) + (extras.center and extras.center.width or 0)
        + marker_left_w + marker_right_w
      if width + reserved <= available then
        local rest = {}
        for i = k + 1, n do
          local it = items[i]
          it.pill_index = it.pill_index and it.pill_index - k
          rest[#rest + 1] = it
        end
        items, n = rest, #rest
        cur = (cur and cur > k) and cur - k or nil
        extras = vim.tbl_extend("force", {}, extras)
        local left = extras.left or { str = "", width = 0 }
        extras.left = { str = left.str .. table.concat(parts), width = left.width + width }
      end
    end
  end

  cur = cur or 1

  -- 中央那一組：jumplist 按鈕（若放中央），trunc_marker_position = "center" 時外側再加兩個截斷標記
  local center
  if extras.center or markers_center then
    local inner = extras.center or { str = "", width = 0 }
    local width = inner.width + (markers_center and (marker_left_w + marker_right_w) or 0)
    center = {
      width = width,
      col = (extras.anchor or math.floor(available / 2)) - math.floor(width / 2),
      inner = inner,
    }
  end
  -- 標記放在邊緣時才佔用兩端的寬度
  local left_w = markers_center and 0 or marker_left_w
  local right_w = markers_center and 0 or marker_right_w
  local extra_w = (extras.left and extras.left.width or 0) + (extras.right and extras.right.width or 0)
    + (center and center.width or 0)
  local room = available - left_w - right_w - extra_w

  -- 排版起點：平常以目前 buffer 為中心往兩側輪流展開；
  -- 捲動後從指定項目往捲動方向排滿，再補另一側
  local seed, prefer = cur, "both"
  if view then
    local found
    for i, it in ipairs(items) do
      if it.key == view.key then
        found = i
        break
      end
    end
    if found then
      seed, prefer = found, view.mode == "start" and "right" or "left"
    else
      view = nil
    end
  end

  local function layout(room_total)
    local first, last = seed, seed
    local used = resolve(seed).width
    local function try_left()
      if first <= 1 then
        return false
      end
      local w = resolve(first - 1).width + sep_width(first - 1)
      if used + w <= room_total then
        first, used = first - 1, used + w
        return true
      end
      return false
    end
    local function try_right()
      if last >= n then
        return false
      end
      local w = resolve(last + 1).width + sep_width(last)
      if used + w <= room_total then
        last, used = last + 1, used + w
        return true
      end
      return false
    end

    if prefer == "both" then
      -- 左右輪流，放滿就停
      local grow_left = true
      while true do
        local progressed = false
        for _ = 1, 2 do
          if grow_left then
            progressed = try_left() or progressed
          else
            progressed = try_right() or progressed
          end
          grow_left = not grow_left
        end
        if not progressed then
          break
        end
      end
    else
      -- 先往捲動方向排滿，剩下的空間再補另一側
      local primary, secondary = try_right, try_left
      if prefer == "left" then
        primary, secondary = try_left, try_right
      end
      while primary() do
      end
      while secondary() do
      end
    end
    return first, last
  end

  local first, last = layout(room)

  -- 固定標籤（groups.options.sticky_label）：最左邊看得到的那一組，標籤被捲出畫面時固定顯示在最左邊，
  -- 隨時看得到是哪一組，也能直接點擊收合（目前所在組的標籤被捲走時，最左邊就是目前的組）
  local sticky
  if (groups.options or {}).sticky_label then
    local pill_index = items[first].pill_index
    if pill_index and pill_index < first then
      sticky = items[pill_index]
      first, last = layout(room - sticky.width)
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

  -- [左側區塊][左標記][固定標籤][buffer…（正中央區塊）…][空白][右標記][右側區塊]，整段剛好佔滿 available
  local left_extra_w = extras.left and extras.left.width or 0
  local right_extra_w = extras.right and extras.right.width or 0
  local sticky_w = sticky and sticky.width or 0
  local content_start = left_extra_w + left_w + sticky_w
  local content_room = available - content_start - right_w - right_extra_w

  -- 中央那一組的字串：標記放中央時，數字依這次排出的範圍（from..to）計算
  local function center_str(from, to)
    if not markers_center then
      return center.inner.str
    end
    return trunc_marker(M.options.left_trunc_marker, count_bufs(1, from - 1), 0)
      .. center.inner.str
      .. trunc_marker(M.options.right_trunc_marker, count_bufs(to + 1, n), 1)
  end

  -- 中央區塊是否對齊畫面中心（空間不夠時改成緊接在 buffer 前面，不補空白）
  local anchored = true

  -- buffer 片段依序排入；有正中央區塊時，跨不過它的 buffer 移到右半邊，左半邊補空白
  local function build(from, to)
    local pieces = {}
    for i = from, to do
      local it = resolve(i)
      pieces[#pieces + 1] = { str = it.str, width = it.width }
      if i < to and sep_width(i) == 1 then
        pieces[#pieces + 1] = {
          str = hl("BufferLineSeparator") .. (it.focused and M.options.separator.focused or M.options.separator.unfocused),
          width = 1,
          sep = true,
        }
      end
    end
    local out, x = {}, 0
    if not center then
      for _, piece in ipairs(pieces) do
        out[#out + 1], x = piece, x + piece.width
      end
      return out, x
    end
    local gap_at = anchored
        and math.min(math.max(center.col - content_start, 0), math.max(content_room - center.width, 0))
      or 0
    local placed = false
    local function place()
      -- 中央區塊前後不放分隔線
      if out[#out] and out[#out].sep then
        x = x - out[#out].width
        table.remove(out)
      end
      out[#out + 1] = { str = hl("BufferLineFill") .. string.rep(" ", math.max(gap_at - x, 0)) .. center_str(from, to) }
      x = math.max(gap_at, x) + center.width
      placed = true
    end
    for _, piece in ipairs(pieces) do
      if not placed and x + piece.width > gap_at then
        place()
        if not piece.sep then
          out[#out + 1], x = piece, x + piece.width
        end
      else
        out[#out + 1], x = piece, x + piece.width
      end
    end
    if not placed then
      place()
    end
    return out, x
  end

  local content, content_width = build(first, last)
  -- 放入正中央區塊後可能超出：從離目前 buffer 較遠的一側減少
  while content_width > content_room and first < last do
    if last > cur then
      last = last - 1
    elseif first < cur then
      first = first + 1
    else
      break
    end
    content, content_width = build(first, last)
  end
  -- 只剩一個項目還是放不下（分頁、側欄佔掉大部分寬度時）：先取消中央區塊的置中留白，再拿掉固定標籤。
  -- 不處理的話整行超出畫面，Vim 會從最左邊截斷，連側欄的 offset 標題一起截掉
  if content_width > content_room and center then
    anchored = false
    content, content_width = build(first, last)
  end
  if content_width > content_room and sticky then
    content_room = content_room + sticky_w
    content_start = content_start - sticky_w
    sticky, sticky_w = nil, 0
    content, content_width = build(first, last)
  end
  -- 還是放不下：拿掉中央區塊（jumplist 按鈕與放在中央的截斷標記），只留目前 buffer
  if content_width > content_room and center then
    center = nil
    content, content_width = build(first, last)
  end

  edge.left = items[first - 1] and items[first - 1].key or nil
  edge.right = items[last + 1] and items[last + 1].key or nil
  edge.first, edge.last = items[1].key, items[n].key

  local parts = {}
  if extras.left then
    parts[#parts + 1] = extras.left.str
  end
  if not markers_center then
    parts[#parts + 1] = (trunc_marker(M.options.left_trunc_marker, count_bufs(1, first - 1), 0))
  end
  if sticky then
    parts[#parts + 1] = sticky.str
  end
  for _, piece in ipairs(content) do
    parts[#parts + 1] = piece.str
  end
  local fill = math.max(content_room - content_width, 0)
  parts[#parts + 1] = hl("BufferLineFill") .. string.rep(" ", fill)
  if not markers_center then
    parts[#parts + 1] = (trunc_marker(M.options.right_trunc_marker, count_bufs(last + 1, n), 1))
  end
  if extras.right then
    parts[#parts + 1] = extras.right.str
  end
  parts[#parts + 1] = hl("BufferLineFill")
  return table.concat(parts), content_start + content_width + fill + right_w + right_extra_w
end

return M
