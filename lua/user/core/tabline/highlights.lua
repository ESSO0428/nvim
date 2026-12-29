-- 新 tabline 的 highlight。沿用 bufferline 的名稱（BufferLine*）與 tabline.nvim 的名稱（tabline_*），
-- 這樣 theme.lua 等處對這些名稱的覆寫在新舊兩種模式都有效。
-- 一律以 default = true 定義：已經被使用者設定過的 highlight 不會被蓋掉。
-- 顏色推算方式參考 bufferline.nvim 的 derive_colors（只取透明背景下實際用到的前景色）。
local M = {}

local api = vim.api

local function get(name, attr)
  local ok, hl = pcall(api.nvim_get_hl, 0, { name = name, link = false })
  if not ok or not hl then
    return nil
  end
  return hl[attr]
end

local function hex(n)
  return n and ("#%06x"):format(n) or nil
end

-- percent < 0 變暗，> 0 變亮（與 bufferline 的 shade_color 相同算法）
local function shade(color, percent)
  if not color then
    return nil
  end
  local function channel(c)
    local v = math.floor(c * (100 + percent) / 100)
    return math.min(math.max(v, 0), 255)
  end
  local r, g, b = math.floor(color / 65536) % 256, math.floor(color / 256) % 256, color % 256
  return ("#%02x%02x%02x"):format(channel(r), channel(g), channel(b))
end

local function set(name, spec)
  spec.default = true
  api.nvim_set_hl(0, name, spec)
end

-- 已建立過的 devicon highlight（ColorScheme 後清空重建）
local devicon_hls = {}

-- 圖示的底色跟著所屬 buffer 的狀態（與 bufferline 相同），例如目前 buffer 有底色時圖示也要有
local STATE_BUFFER_HL = { Selected = "BufferLineBufferSelected", Visible = "BufferLineBufferVisible", [""] = "BufferLineBackground" }

---@param icon_hl string devicons 的 highlight，例如 DevIconPy
---@param state string "Selected" | "Visible" | ""
---@return string
function M.devicon(icon_hl, state)
  local name = "BufferLine" .. icon_hl .. state
  if not devicon_hls[name] then
    api.nvim_set_hl(0, name, { fg = hex(get(icon_hl, "fg")), bg = hex(get(STATE_BUFFER_HL[state], "bg")) })
    devicon_hls[name] = true
  end
  return name
end

-- Nvim.builtin.bufferline.highlights 的 key（bufferline 的命名）轉成 highlight 名稱：
-- buffer_selected -> BufferLineBufferSelected、error_diagnostic_selected -> BufferLineErrorDiagnosticSelected
local function group_name(key)
  return "BufferLine" .. key:gsub("^%l", string.upper):gsub("_(%l)", string.upper)
end

--- 套用 Nvim.builtin.bufferline.highlights（與 bufferline.nvim 共用的覆寫設定），與目前的值合併
local function apply_user_overrides()
  local overrides = vim.tbl_get(Nvim or {}, "builtin", "bufferline", "highlights")
  if type(overrides) ~= "table" then
    return
  end
  for key, spec in pairs(overrides) do
    if type(spec) == "table" then
      local name = group_name(key)
      local current = api.nvim_get_hl(0, { name = name, link = false })
      local merged = vim.tbl_extend("force", current, spec)
      merged.default = nil
      api.nvim_set_hl(0, name, merged)
    end
  end
end

function M.setup()
  devicon_hls = {}

  local comment_fg = get("Comment", "fg") or get("Normal", "fg")
  local normal_fg = get("Normal", "fg")
  local string_fg = get("String", "fg")
  local indicator_fg = get("TabLineSel", "bg") or get("TabLineSel", "fg")

  set("BufferLineFill", { fg = hex(comment_fg) })
  set("BufferLineBackground", { fg = hex(comment_fg), italic = true })
  set("BufferLineBuffer", { fg = hex(comment_fg) })
  set("BufferLineBufferVisible", { fg = hex(comment_fg) })
  set("BufferLineBufferSelected", { fg = hex(normal_fg), bold = true })

  set("BufferLineIndicatorSelected", { fg = hex(indicator_fg) })
  set("BufferLineIndicatorVisible", {})

  set("BufferLineModified", { fg = hex(string_fg) })
  set("BufferLineModifiedVisible", { fg = hex(string_fg) })
  set("BufferLineModifiedSelected", { fg = hex(string_fg) })

  set("BufferLineCloseButton", { fg = hex(comment_fg) })
  set("BufferLineCloseButtonVisible", { fg = hex(comment_fg) })
  set("BufferLineCloseButtonSelected", { fg = hex(normal_fg) })

  local duplicate_fg = shade(comment_fg, -5)
  set("BufferLineDuplicate", { fg = duplicate_fg, italic = true })
  set("BufferLineDuplicateVisible", { fg = duplicate_fg, italic = true })
  set("BufferLineDuplicateSelected", { fg = duplicate_fg, italic = true })

  -- 診斷：名稱用等級顏色（目前 buffer 粗斜體），數量用暗 25% 的顏色（與 bufferline 的 derive_colors 相同）
  local diag_colors = {
    Error = get("DiagnosticError", "fg") or get("DiagnosticError", "sp") or get("Error", "fg"),
    Warning = get("DiagnosticWarn", "fg") or get("DiagnosticWarn", "sp") or get("WarningMsg", "fg"),
    Info = get("DiagnosticInfo", "fg") or get("DiagnosticInfo", "sp") or normal_fg,
    Hint = get("DiagnosticHint", "fg") or get("DiagnosticHint", "sp") or get("Directory", "fg"),
  }
  local dim_comment = shade(comment_fg, -25)
  for level, color in pairs(diag_colors) do
    local dim = shade(color, -25)
    set("BufferLine" .. level, { fg = hex(comment_fg), sp = hex(color) })
    set("BufferLine" .. level .. "Visible", { fg = hex(comment_fg), sp = hex(color) })
    set("BufferLine" .. level .. "Selected", { fg = hex(color), sp = hex(color), bold = true, italic = true })
    set("BufferLine" .. level .. "Diagnostic", { fg = dim_comment, sp = dim })
    set("BufferLine" .. level .. "DiagnosticVisible", { fg = dim_comment })
    set("BufferLine" .. level .. "DiagnosticSelected", { fg = dim, sp = dim, bold = true, italic = true })
  end
  set("BufferLineDiagnostic", { fg = dim_comment })
  set("BufferLineDiagnosticVisible", { fg = dim_comment })
  set("BufferLineDiagnosticSelected", { fg = shade(normal_fg, -25), bold = true, italic = true })

  set("BufferLineSeparator", {})
  set("BufferLineSeparatorVisible", {})
  set("BufferLineSeparatorSelected", {})
  set("BufferLineTruncMarker", { fg = hex(comment_fg) })
  -- 分組標籤 █名稱█：█ 用前景色、名稱用同色背景，形成 pill 形狀
  set("BufferLineGroupSeparator", { fg = hex(comment_fg) })
  set("BufferLineGroupLabel", { bg = hex(comment_fg) })
  set("BufferLineJumpDisabled", { link = "Comment" })

  -- 分頁區（與 tabline.nvim 相同：a = 目前分頁，b = 其他分頁，c = 填滿）
  set("tabline_a_normal", { link = "lualine_a_normal" })
  set("tabline_b_normal", { link = "lualine_b_normal" })
  set("tabline_c_normal", { link = "lualine_c_normal" })
  local a_bg = get("tabline_a_normal", "bg")
  local b_bg = get("tabline_b_normal", "bg")
  local c_bg = get("tabline_c_normal", "bg")
  set("tabline_a_to_b", { fg = hex(a_bg), bg = hex(b_bg) })
  set("tabline_b_to_a", { fg = hex(b_bg), bg = hex(a_bg) })
  set("tabline_b_to_c", { fg = hex(b_bg), bg = hex(c_bg) })
  set("tabline_c_to_b", { fg = hex(c_bg), bg = hex(b_bg) })
  set("tabline_a_to_c", { fg = hex(a_bg), bg = hex(c_bg) })
  set("tabline_c_to_a", { fg = hex(c_bg), bg = hex(a_bg) })

  -- 最後套用使用者的覆寫（lua/user/builtin/bufferline.lua 的 Nvim.builtin.bufferline.highlights）
  apply_user_overrides()

  -- 收合的組裡有目前 buffer：標籤用目前 buffer 指示條的顏色（在覆寫之後才知道），文字用編輯區底色（背景透明時沿用預設前景色）
  local active = get("BufferLineIndicatorSelected", "fg") or normal_fg
  set("BufferLineGroupSeparatorSelected", { fg = hex(active) })
  set("BufferLineGroupLabelSelected", { fg = hex(get("Normal", "bg")), bg = hex(active), bold = true })

  -- 檔案不存在：刪除線 + 錯誤色；目前 buffer 的底色跟著 BufferLineBufferSelected（在覆寫之後才知道）
  local missing_fg = hex(get("DiagnosticError", "fg") or get("Error", "fg"))
  set("BufferLineMissing", { fg = missing_fg, strikethrough = true })
  set("BufferLineMissingVisible", { fg = missing_fg, strikethrough = true })
  set("BufferLineMissingSelected", {
    fg = missing_fg,
    bg = hex(get("BufferLineBufferSelected", "bg")),
    strikethrough = true,
    bold = true,
  })
end

return M
