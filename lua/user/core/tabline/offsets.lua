-- 側欄 offset：版面最左或最右的視窗是側欄（neo-tree、undotree、DAP、edgy 的側欄…）時，
-- 在 tabline 對應位置留出同寬的區塊並顯示標題。行為與 bufferline.nvim 的 offset.lua 相同。
-- 清單讀 Nvim.builtin.bufferline.options.offsets（lua/user/builtin/bufferline.lua，edgy.lua 會自動補上
-- edgy 的側欄），與 bufferline.nvim 共用。
local M = {}

local api, fn = vim.api, vim.fn

local function truncate(text, limit)
  if api.nvim_strwidth(text) <= limit then
    return text
  end
  return fn.strcharpart(text, 0, math.max(limit - 1, 0)) .. "…"
end

-- 標題置中（或依 text_align 靠左、靠右），寬度剛好 size
local function section(size, offset, is_left)
  local text = offset.text
  if type(text) == "function" then
    local ok, value = pcall(text)
    text = ok and value or nil
  end
  text = text or string.rep(" ", math.max(size - 2, 0))

  local text_size, left, right = api.nvim_strwidth(text), 0, 0
  local align = offset.text_align or "center"
  if text_size + 2 >= size then
    text = truncate(text, size - 2)
    left, right = 1, 1
  else
    local remainder = size - text_size
    if align == "left" then
      left, right = 1, remainder - 1
    elseif align == "right" then
      left, right = remainder - 1, 1
    else
      left, right = math.ceil(remainder / 2), math.floor(remainder / 2)
    end
  end

  local hl = "%#" .. (offset.highlight or "BufferLineFill") .. "#"
  local str = hl .. string.rep(" ", left) .. text:gsub("%%", "%%%%") .. string.rep(" ", right)
  if offset.separator then
    local sep = "%#BufferLineOffsetSeparator#" .. (type(offset.separator) == "string" and offset.separator or "│")
    str = is_left and (str .. sep) or (sep .. str)
  end
  return str
end

-- 版面的頂層：一路取第一個 col 的第一個元素（最上面的視窗決定 offset，與 bufferline 相同）
local function top_layout(layout)
  while layout[1] == "col" do
    layout = layout[2][1]
  end
  return layout
end

-- leaf，或上下分割的 col（取最上面那個），回傳視窗 id
local function window_of(node)
  if node[1] == "leaf" then
    return node[2]
  elseif node[1] == "col" and type(node[2]) == "table" and node[2][1] and node[2][1][1] == "leaf" then
    return node[2][1][2]
  end
end

---@return {left: string, left_size: integer, right: string, right_size: integer}
function M.get()
  local result = { left = "", left_size = 0, right = "", right_size = 0 }
  local offsets = vim.tbl_get(Nvim or {}, "builtin", "bufferline", "options", "offsets")
  if type(offsets) ~= "table" or #offsets == 0 then
    return result
  end
  local layout = top_layout(fn.winlayout())
  if layout[1] ~= "row" then
    return result
  end
  local row = layout[2]
  local edges = { { node = row[1], is_left = true } }
  if #row > 1 then
    edges[2] = { node = row[#row], is_left = false }
  end

  for _, offset in ipairs(offsets) do
    for _, edge in ipairs(edges) do
      local win = window_of(edge.node)
      if win and api.nvim_win_is_valid(win) then
        local buf = api.nvim_win_get_buf(win)
        if fn.getbufvar(buf, "&filetype") == offset.filetype then
          local width = api.nvim_win_get_width(win) + (offset.padding or 0)
          local str = section(width, offset, edge.is_left)
          if offset.separator then
            width = width + 1
          end
          if edge.is_left then
            result.left, result.left_size = str, width
          else
            result.right, result.right_size = str, width
          end
        end
      end
    end
  end
  return result
end

return M
