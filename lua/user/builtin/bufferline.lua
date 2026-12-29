Nvim.builtin = Nvim.builtin or {}
Nvim.builtin.bufferline = Nvim.builtin.bufferline or {}
Nvim.builtin.bufferline.options = Nvim.builtin.bufferline.options or {}

-- bufferline 每次 render 對每個 buffer 呼叫一次 custom_filter，且每次傳入同一個 buf_nums table。
-- 「有沒有 log buffer」以 buf_nums 為 key 快取（weak key，render 結束後自動回收），
-- 避免每個 buffer 都掃一遍全部 buffer（O(n²)）。
-- 讀其他 buffer 的 filetype 用 getbufvar：vim.bo[b] / nvim_get_option_value 會切換 buffer context，
-- 約慢 100 倍（138 個 buffer 時整個 tabline 重算要 2 秒，buffer 進入 / 離開 modified 狀態時就會卡住）。
local function is_ft(b, ft)
  return vim.fn.getbufvar(b, "&filetype") == ft
end

local has_log_cache = setmetatable({}, { __mode = "k" })

local function has_log_buffer(buf_nums)
  local cached = has_log_cache[buf_nums]
  if cached == nil then
    cached = false
    for _, b in ipairs(buf_nums) do
      if is_ft(b, "log") then
        cached = true
        break
      end
    end
    has_log_cache[buf_nums] = cached
  end
  return cached
end

local function custom_filter(buf, buf_nums)
  if not buf_nums or not has_log_buffer(buf_nums) then
    return true
  end

  local tab_num = vim.fn.tabpagenr()
  local last_tab = vim.fn.tabpagenr("$")
  local is_log = is_ft(buf, "log")

  if last_tab == 1 then
    return true
  end

  return (tab_num == last_tab and is_log) or (tab_num ~= last_tab and not is_log)
end

local function diagnostics_indicator(num, _, diagnostics, _)
  local result = {}
  local symbols = {
    error = "",
    warning = "",
    info = "",
  }

  for name, count in pairs(diagnostics) do
    if symbols[name] and count > 0 then
      table.insert(result, symbols[name] .. " " .. count)
    end
  end

  result = table.concat(result, " ")
  return #result > 0 and result or ""
end

local function jumplist_state()
  local jumps, idx = unpack(vim.fn.getjumplist())

  return {
    back = #jumps > 0 and idx > 0,
    forward = #jumps > 0 and idx < #jumps - 1,
  }
end

local function jumplist_state_changed(a, b)
  if not a or not b then
    return true
  end

  return a.back ~= b.back
      or a.forward ~= b.forward
end

-----------------------------------------------------------------------
-- Bufferline cache invalidate hook
--
-- 在真正的 bufferline config 載入完成後，
-- install_bufferline_render_cache() 會覆寫這個 function。
-----------------------------------------------------------------------

_G.BufferlineCacheInvalidate = function()
end

-- IDE-style jumplist Back / Forward
local function jump_and_refresh(keys)
  local before = jumplist_state()

  local termcodes =
      vim.api.nvim_replace_termcodes(
        keys,
        true,
        false,
        true
      )

  vim.api.nvim_feedkeys(termcodes, "n", false)

  -- feedkeys 不保證在這個 Lua function return 前完成，
  -- 所以排到下一輪 event loop 再檢查 jumplist。
  vim.schedule(function()
    local after = jumplist_state()

    if jumplist_state_changed(before, after) then
      _G.BufferlineCacheInvalidate()
    end
  end)
end

_G.BufferlineJumpBack = function(...)
  jump_and_refresh("<C-o>")
end

_G.BufferlineJumpForward = function(...)
  jump_and_refresh("<C-i>")
end

-- jumplist 按鈕的位置（只有 lualine 版 tabline 看這個值）："left" / "center"（整行正中央）/ "right"，
-- 未設定時不顯示。bufferline.nvim 模式一律顯示在最左邊（custom_areas.left）。
Nvim.builtin.bufferline.jumplist_buttons = "center"

vim.api.nvim_set_hl(0, "BufferLineJumpDisabled", {
  link = "Comment",
})

Nvim.builtin.bufferline.highlights = vim.tbl_deep_extend("force", Nvim.builtin.bufferline.highlights or {}, {
  background = {
    italic = true,
  },
  buffer_selected = {
    bold = true,
  },
})

Nvim.builtin.bufferline.options = vim.tbl_deep_extend("force", {
  themable = true,
  get_element_icon = nil,
  show_duplicate_prefix = true,
  duplicates_across_groups = true,
  auto_toggle_bufferline = true,
  move_wraps_at_ends = false,
  groups = {
    items = {},
    options = { toggle_hidden_on_enter = true },
  },
  custom_areas = {
    left = function()
      local state = jumplist_state()

      return {
        {
          text = "%@v:lua.BufferlineJumpBack@"
              .. "  "
              .. "%X",
          link = state.back
              and "Normal"
              or "BufferLineJumpDisabled",
        },
        {
          text =
              "%@v:lua.BufferlineJumpForward@"
              .. "  "
              .. "%X",
          link = state.forward
              and "Normal"
              or "BufferLineJumpDisabled",
        },
        {
          text = " ",
          link = "BufferLineFill",
        },
      }
    end,
  },
  mode = "buffers",
  numbers = "none",
  -- close_command = "bdelete! %d",
  close_command = "ForceBufferLineKill %d",
  right_mouse_command = "vert sbuffer %d",
  left_mouse_command = "buffer %d",
  middle_mouse_command = nil,
  indicator = {
    icon = "▎",
    style = "icon",
  },
  buffer_close_icon = "󰅖",
  modified_icon = "",
  close_icon = "",
  left_trunc_marker = "",
  right_trunc_marker = "",
  -- 點截斷標記捲到盡頭時接回另一端（只有 lualine 版 tabline 支援，bufferline.nvim 會忽略；未設定時關閉）
  scroll_wrap = true,
  -- 截斷標記的位置（只有 lualine 版 tabline 支援）："edge"（buffer 區塊最左、最右，未設定時的預設）/
  -- "center"（畫面正中央，jumplist 按鈕的外側）
  trunc_marker_position = "center",
  name_formatter = function(buf)
    if buf.name:match("%.md") then
      return vim.fn.fnamemodify(buf.name, ":t:r")
    end
  end,
  max_name_length = 18,
  max_prefix_length = 15,
  truncate_names = true,
  tab_size = 18,
  diagnostics = "nvim_lsp",
  diagnostics_update_in_insert = false,
  diagnostics_indicator = diagnostics_indicator,
  custom_filter = custom_filter,
  offsets = {
    {
      filetype = "undotree",
      text = "Undotree",
      highlight = "PanelHeading",
      padding = 1,
    },
    {
      filetype = "NvimTree",
      text = "Explorer",
      highlight = "PanelHeading",
      padding = 1,
    },
    {
      filetype = "DiffviewFiles",
      text = "Diff View",
      highlight = "PanelHeading",
      padding = 1,
    },
    {
      filetype = "flutterToolsOutline",
      text = "Flutter Outline",
      highlight = "PanelHeading",
    },
    {
      filetype = "lazy",
      text = "Lazy",
      highlight = "PanelHeading",
      padding = 1,
    },
  },
  color_icons = true,
  show_buffer_icons = true,
  show_buffer_close_icons = true,
  show_close_icon = false,
  show_tab_indicators = false,
  persist_buffer_sort = true,
  separator_style = "thin",
  enforce_regular_tabs = false,
  always_show_bufferline = true,
  hover = {
    enabled = false,
    delay = 200,
    reveal = { "close" },
  },
  sort_by = "id",
  debug = { logging = false },
}, Nvim.builtin.bufferline.options or {})

local dap_filetypes = { "dapui_scopes", "dapui_breakpoints", "dapui_stacks", "dapui_watches" }

for _, filetype in ipairs(dap_filetypes) do
  table.insert(Nvim.builtin.bufferline.options.offsets, {
    filetype = filetype,
    text = "DAP",
    highlight = "PanelHeading",
    padding = 1
  })
end
