return {
  {
    "nvim-neotest/neotest",
    dependencies = {
      "nvim-neotest/nvim-nio",
      "antoinemadec/FixCursorHold.nvim",
      "nvim-neotest/neotest-python",
    },
    cmd = { "Neotest", "NeotestFile", "NeotestNearest", "NeotestSuite", "NeotestSummary", "NeotestJump" },
    config = function()
      -- 掃描專案找測試檔時，跳過 git 忽略的目錄（data/、outputs/、runs/ 這類大型資料目錄），
      -- 否則第一次啟動要掃完整個專案，掃完之前 run.run() 找不到目前檔案的測試。
      -- 開頭是 . 的目錄 neotest 本來就會跳過；不是 git repo 時不額外排除。
      local ignored_sets = {}
      local function is_git_ignored(rel_path, root)
        if ignored_sets[root] == nil then
          local dirs = require("user.lsp.helpers").git_ignored_dirs(root)
          ignored_sets[root] = dirs and vim.iter(dirs):fold({}, function(set, dir)
            set[dir] = true
            return set
          end) or false
        end
        return ignored_sets[root] and ignored_sets[root][rel_path:gsub("\\", "/")] or false
      end

      require("neotest").setup({
        discovery = {
          filter_dir = function(_, rel_path, root)
            return not is_git_ignored(rel_path, root)
          end,
        },
        adapters = {
          require("neotest-python")({
            dap = {
              justMyCode = false,
              console = "integratedTerminal"
            },
            -- args = { "--log-level", "DEBUG" },
            args = { "-vv", "-s" },
            runner = "pytest"
          }),
        }
      })
    end
  },
}
