local M = {}
function M.setup()
  require("bigfile").setup {
    filesize = 1,
    pattern = { "*" },
    features = {
      "indent_blankline",
      "illuminate",
      "lsp",
      "treesitter",
      "syntax",
      "matchparen",
      "vimopts",
      "filetype",
      {
        name = "mymatchparen",
        opts = {
          defer = false,
        },
        disable = function()
          vim.cmd "set nowrap"
          vim.cmd "set nofoldenable"
          vim.cmd "setlocal nospell"
          vim.cmd "setlocal cursorline"

          local ok_rainbow, rainbow = pcall(require, "rainbow-delimiters")
          if ok_rainbow then
            rainbow.disable(0)
          end

          local ok_session_utils, session_utils = pcall(require, "session_manager.utils")
          local is_session_loading = ok_session_utils and session_utils.session_loading
          if is_session_loading then
            return
          end

          if vim.g.vim_pid == nil then
            vim.g.vim_pid = vim.fn.getpid()
          end

          local pid_info = vim.g.vim_pid and ("(CURRENT PID: " .. vim.g.vim_pid .. ")") or ""
          local bufnr = vim.api.nvim_get_current_buf()
          local fileName = vim.api.nvim_buf_get_name(bufnr)
          local choice = vim.fn.input(table.concat({
            table.concat({ pid_info, "File is large file, Do you want to continue loading?" }, " "),
            "[n]ot open",
            "[s]ecurity session save and open",
            "[y]es directly open",
            "[v]iew with external viewer",
            "choice(s/y/v/n): ",
          }, "\n"))

          -- NOTE: 這裡在 BufReadPre 內執行（defer = false），Neovim 禁止在 *ReadPre 切換或刪除
          -- 目前 buffer（E201），否則會中斷讀檔並跳出錯誤，外部檢視器的選單也可能被蓋掉。
          -- 所以 b# / bd / 開檢視器都排到讀檔事件結束後再做（檔案會先讀進來再刪掉，此時
          -- bigfile 已關掉 treesitter / lsp / syntax 等）。
          local function leave_and_delete(after)
            vim.schedule(function()
              if vim.api.nvim_buf_is_valid(bufnr) then
                if vim.api.nvim_get_current_buf() == bufnr then
                  local alt = vim.fn.bufnr "#"
                  if alt > 0 and alt ~= bufnr and vim.api.nvim_buf_is_valid(alt) and vim.bo[alt].buflisted then
                    vim.api.nvim_set_current_buf(alt)
                  else
                    vim.cmd "enew" -- 沒有上一個 buffer（例如 `nvim bigfile`）時 b# 會 E23
                  end
                end
                pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
              end
              if after then
                after()
              end
            end)
          end

          if choice == "s" then
            leave_and_delete(function()
              vim.defer_fn(function()
                vim.cmd "SessionManager save_current_session"
                vim.cmd("e " .. vim.fn.fnameescape(fileName))
              end, 50)
            end)
          elseif choice == "y" then
            -- Continue with default settings.
          elseif choice == "v" then
            leave_and_delete(function()
              Nvim.FileTool.file_viewer.open_bigfile_viewer(fileName)
            end)
          else
            leave_and_delete()
          end
        end,
      },
    },
  }
end
return M
