return {
  {
    "zbirenbaum/copilot.lua",
    event = { "LspAttach", "InsertEnter", "TextChangedI" },
    cmd = "Copilot",
    dependencies = {
      {
        "copilotlsp-nvim/copilot-lsp",
        init = function()
          vim.g.copilot_nes_debounce = 150

          -- NES 的 normal mode <Tab> / <S-Tab>，參考 copilot-lsp README 的 init 寫法，但不用 expr：
          -- - 全域映射：diffview 這類外掛的 buffer-local <Tab> 會自動優先，不會被包住。
          -- - 非 expr：expr 期間有 textlock（不能切換視窗，E565），游標移動也會被還原，
          --   walk_cursor_start_edit 在 expr 裡無效。
          -- copilot.lua 的 nes.keymap 因此設為 false（見 user/config/plugins/Copilot.lua）。
          -- 沒有建議時執行原本的全域映射（keymap.vim 的 <Tab> >>_、<S-Tab> <<_；它在 opt.lua 中
          -- source，比 lazy 執行 init 早），沒有原映射才用 default。
          local function has_nes()
            return vim.b[vim.api.nvim_get_current_buf()].nes_state ~= nil
          end

          local function fallback_for(lhs, default_keys)
            local prev = vim.fn.maparg(lhs, "n", false, true)
            return function()
              local count = vim.v.count > 0 and tostring(vim.v.count) or ""
              if prev.callback then
                prev.callback()
              elseif prev.rhs and prev.rhs ~= "" then
                local mode = prev.noremap == 1 and "n" or "m"
                vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(count .. prev.rhs, true, false, true), mode, false)
              elseif default_keys then
                vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(count .. default_keys, true, false, true), "n", false)
              end
            end
          end

          -- 終端機分不出 <Tab> 與 <C-i>：沒有原映射時，<Tab> 照 README 執行內建的 jumplist 往前跳
          local tab_fallback = fallback_for("<Tab>", "<C-i>")
          local stab_fallback = fallback_for("<S-Tab>", nil)

          vim.keymap.set("n", "<Tab>", function()
            if has_nes() then
              -- 先跳到建議開頭；已在開頭就套用建議並跳到結尾
              local nes = require("copilot-lsp.nes")
              local _ = nes.walk_cursor_start_edit() or (nes.apply_pending_nes() and nes.walk_cursor_end_edit())
              return
            end
            tab_fallback()
          end, { desc = "Copilot NES: accept (otherwise the original <Tab>)" })

          vim.keymap.set("n", "<S-Tab>", function()
            if has_nes() then
              require("copilot-lsp.nes").clear()
              return
            end
            stab_fallback()
          end, { desc = "Copilot NES: dismiss (otherwise the original <S-Tab>)" })
        end,
        config = function()
          -- HACK: [261201] commit 1b6d827 的 hl_text_to_virt_lines 遇到巢狀 treesitter capture
          -- （同起點、不同終點，例如 markdown 的 `- [ ] item`）會 assert "Unexpected start column"。
          -- 上色失敗時改回傳無語法上色的純文字，upstream 修好後移除。
          local util = require("copilot-lsp.util")
          local orig = util.hl_text_to_virt_lines
          util.hl_text_to_virt_lines = function(text, lang)
            local ok, res = pcall(orig, text, lang)
            if ok then
              return res
            end
            return vim.tbl_map(function(line)
              return { { line, { "Normal", "CopilotLspNesAdd" } } }
            end, vim.split(text, "\n"))
          end
        end,
      },
    },
    config = function()
      require("user.config.plugins.Copilot").setup()
    end,
  },
  {
    "giuxtaposition/blink-cmp-copilot",
    event = "InsertEnter",
  },
  {
    "pxwg/blink-cmp-copilot-chat",
    lazy = true,
  },
  {
    "CopilotC-Nvim/CopilotChat.nvim",
    cmd = { "CopilotChat", "CopilotChatToggle" },
    -- NOTE: If you can't activate the plugin, please check the following:
    -- 1. Check if the $XDG_RUNTIME_DIR directory exists.
    -- 2. Verify the permissions of $XDG_RUNTIME_DIR:
    --    - Use the command `ls -ld $XDG_RUNTIME_DIR` to check its existence and permissions.
    -- 3. If the directory does not exist, create it with: `mkdir -p $XDG_RUNTIME_DIR`.
    -- 4. Set appropriate permissions:
    --    - For example, you can use `chmod 755 $XDG_RUNTIME_DIR`
    --    - Alternatively, use `chmod 777 $XDG_RUNTIME_DIR`
    dependencies = {
      { "zbirenbaum/copilot.lua" },
      { "nvim-lua/plenary.nvim" }, -- for curl, log wrapper
    },
    keys = {
      {
        "<leader>uki",
        function()
          require("user.copilot").quickchat(false)
        end,
        desc = "CopilotChat: quick chat panel",
      },
      {
        "<leader>uki",
        function()
          require("user.copilot").quickchat_visual(false)
        end,
        mode = { "v" },
        desc = "CopilotChat: quick chat panel",
      },
      {
        "<leader>ukw",
        function()
          require("user.copilot").no_context_chat()
        end,
        desc = "CopilotChat: no context chat",
      },
      {
        "<leader>uka",
        function()
          require("user.copilot").quickchat(true)
        end,
        desc = "CopilotChat: quick chat",
      },
      {
        "<leader>uka",
        function()
          require("user.copilot").quickchat_visual(true)
        end,
        mode = { "v" },
        desc = "CopilotChat: quick chat",
      },
      {
        "<leader>ukk",
        function()
          require("user.copilot").prompt_action()
        end,
        desc = "CopilotChat: prompt action",
      },
      {
        "<leader>ukk",
        function()
          require("user.copilot").prompt_action()
        end,
        mode = { "v" },
        desc = "CopilotChat: prompt action",
      },
    },
    config = function()
      require("user.copilot").setup()
    end,
  },
}
