local helpers = require("user.lsp.helpers")

return {
  single_file_support = true,
  filetypes = { "python" },
  root_dir = helpers.python_root_dir,
  -- exclude 依這個 client 的 root_dir 計算（git 忽略的目錄是相對於 root 的路徑）；
  -- config.settings 與 client 共用同一個 table，就地修改即可
  before_init = function(_, config)
    config.settings.basedpyright.analysis.exclude =
        helpers.lsp_register_species_exclude("python", config.root_dir)
  end,
  settings = {
    basedpyright = {
      analysis = {
        autoSearchPaths = true,
        autoImportCompletions = true,
        diagnosticMode = "openFilesOnly",
        useLibraryCodeForTypes = true,
        reportMissingTypeStubs = false,
        typeCheckingMode = "basic",
        enableTypeIgnoreComments = true,
        -- exclude 在 before_init 設定
      },
    },
  },
}
