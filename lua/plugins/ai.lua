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
