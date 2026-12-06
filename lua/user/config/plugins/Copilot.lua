local M = {}

function M.setup()
  require("copilot").setup {
    suggestion = {
      enabled = true,
      auto_trigger = true,
      hide_during_completion = true,
      debounce = 15,
      trigger_on_accept = true,
      keymap = {
        -- NOTE: Let blink.cmp own <Tab> to avoid duplicate mappings.
        -- See: https://github.com/zbirenbaum/copilot.lua/issues/670
        -- accept = "<Tab>",
        accept = false,
        accept_word = false,
        accept_line = false,
        next = "<M-]>",
        prev = "<M-[>",
        dismiss = "<C-]>",
        toggle_auto_trigger = false,
      },
    },
    panel = {
      enabled = false,
    },
    nes = {
      enabled = true,
      -- NOTE: 不讓 copilot.lua 註冊 NES 的 <Tab> / <S-Tab>：它會在每個 buffer 用 expr 映射包住原本的
      -- buffer-local 映射，沒有建議時在 expr 裡呼叫原映射。diffview 的 <Tab>（下一個檔案）要切換視窗，
      -- 在 expr 的 textlock 中會報 E565。改為在 plugins/ai.lua 的 copilot-lsp init 設定全域、非 expr 映射。
      keymap = {
        accept_and_goto = false,
        accept = false,
        dismiss = false,
      },
    },
    filetypes = {
      -- upstream internal defaults copied locally so behavior is explicit
      markdown = true,
      yaml = true,
      help = false,
      gitcommit = false,
      gitrebase = false,
      hgcommit = false,
      svn = false,
      cvs = false,
      ["."] = false,

      ["dapui_scopes"] = false,
      ["dapui_breakpoints"] = false,
      ["dapui_stacks"] = false,
      ["dapui_watches"] = false,
      ["dap-repl"] = false,
      ["dapui_console"] = false,
    },
  }
end

return M
