-- jumplist 按鈕（往回 <C-o>、往前 <C-i>，不能跳時變灰）。
-- 直接用 Nvim.builtin.bufferline.options.custom_areas.left()（lua/user/builtin/bufferline.lua）產生的片段，
-- 圖示、highlight、點擊行為與 bufferline.nvim 模式完全相同。
-- 位置由 Nvim.builtin.bufferline.jumplist_buttons 決定："left" / "center" / "right"，未設定時不顯示。
local M = {}

---@return "left"|"center"|"right"|nil
function M.placement()
  local value = vim.tbl_get(Nvim or {}, "builtin", "bufferline", "jumplist_buttons")
  if value == "left" or value == "center" or value == "right" then
    return value
  end
  return nil
end

---@return string str, integer width
function M.render()
  local area = vim.tbl_get(Nvim or {}, "builtin", "bufferline", "options", "custom_areas", "left")
  if type(area) ~= "function" then
    return "", 0
  end
  local ok, segments = pcall(area)
  if not ok or type(segments) ~= "table" then
    return "", 0
  end
  local parts = {}
  for _, seg in ipairs(segments) do
    parts[#parts + 1] = "%#" .. (seg.link or seg.highlight or "BufferLineFill") .. "#" .. (seg.text or "")
  end
  local str = table.concat(parts)
  return str, vim.api.nvim_eval_statusline(str, { use_tabline = true }).width
end

return M
