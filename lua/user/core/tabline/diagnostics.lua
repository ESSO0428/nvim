-- 每個 buffer 的診斷數量。行為與 bufferline.nvim 的 diagnostics = "nvim_lsp" 相同：
--   - 統計各等級數量與最嚴重等級（error > warning > info > hint）
--   - 顯示文字由 Nvim.builtin.bufferline.options.diagnostics_indicator(count, level, errors, ctx) 產生
--   - insert 模式且 vim.diagnostic.config().update_in_insert 為 false 時沿用上一次的結果
-- 效能：只在 DiagnosticChanged（離開 insert 模式時）重算並快取，重畫時不呼叫 vim.diagnostic.get()。
local M = {}

local SEVERITY = { "error", "warning", "info", "hint" }

---@type table<integer, {count: integer, level: string, errors: table<string, integer>}>
local summary = {}
local dirty = true

function M.mark_dirty()
  dirty = true
end

local function enabled()
  return vim.tbl_get(Nvim or {}, "builtin", "bufferline", "options", "diagnostics") == "nvim_lsp"
end

local function in_insert()
  local mode = vim.api.nvim_get_mode().mode
  return mode:sub(1, 1) == "i" or mode:sub(1, 1) == "R"
end

local function recompute()
  local result = {}
  for _, d in ipairs(vim.diagnostic.get()) do
    if vim.diagnostic.is_enabled({ ns_id = d.namespace, bufnr = d.bufnr }) then
      local r = result[d.bufnr]
      if not r then
        r = { count = 0, severity = 5, errors = {} }
        result[d.bufnr] = r
      end
      local name = SEVERITY[d.severity] or "other"
      r.count = r.count + 1
      r.errors[name] = (r.errors[name] or 0) + 1
      if d.severity and d.severity < r.severity then
        r.severity = d.severity
      end
    end
  end
  for _, r in pairs(result) do
    r.level = SEVERITY[r.severity] or "other"
    r.severity = nil
  end
  summary = result
end

---@param buf integer
---@return {text: string, level: string}? 沒有診斷或未啟用時回傳 nil
function M.get(buf)
  if not enabled() then
    return nil
  end
  if dirty and not (in_insert() and not vim.diagnostic.config().update_in_insert) then
    recompute()
    dirty = false
  end
  local r = summary[buf]
  if not r or r.count < 1 then
    return nil
  end
  local indicator = vim.tbl_get(Nvim, "builtin", "bufferline", "options", "diagnostics_indicator")
  local text = (" (%d)"):format(r.count)
  if type(indicator) == "function" then
    local ok, value = pcall(indicator, r.count, r.level, r.errors, { buffer = { id = buf }, tab = { id = buf } })
    text = ok and value or ""
  end
  return { text = text or "", level = r.level }
end

--- highlight 名稱的等級部分（BufferLine<Level>…）
M.HL_LEVEL = { error = "Error", warning = "Warning", info = "Info", hint = "Hint", other = "Diagnostic" }

return M
