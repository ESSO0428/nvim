-- HACK: [261229] blink.cmp（v1.10.2，upstream main 也一樣）的 select_next / select_prev 用 vim.schedule
-- 延後選取。真正執行時，選單可能已經換成 "Loading..." 或比較短的新結果，menu buffer 的行數比要選的
-- 項目編號少，nvim_win_set_cursor 就報 "Invalid cursor line: out of range"。
-- 這裡只包住補全選單視窗的 set_cursor，把行數限制在 menu buffer 現有的行數內。
-- upstream 修好後移除（blink/cmp/completion/windows/menu.lua 的 set_selected_item_idx）。
-- Linux（~/.config/nvim）與 Windows（dotfiles）共用同一份檔案。
local M = {}

function M.apply()
  local ok, menu = pcall(require, "blink.cmp.completion.windows.menu")
  if not ok or not menu.win or menu.win._user_clamp_cursor then
    return
  end

  local win = menu.win
  local orig_set_cursor = win.set_cursor
  win._user_clamp_cursor = true

  function win:set_cursor(cursor)
    local winnr = self:get_win()
    if winnr and vim.api.nvim_win_is_valid(winnr) then
      local line_count = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(winnr))
      if cursor[1] > line_count then
        cursor = { line_count, cursor[2] }
      end
    end
    return orig_set_cursor(self, cursor)
  end
end

return M
