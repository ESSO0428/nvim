local dap = require('dap')
local launch_config = {}
local attach_config = {}
local example_launch_config = {}
local example_attach_config = {}

-- debugpy 用 Mason 安裝的那份：adapter 會把「自己那份」debugpy 注入被偵錯的程式（例如專案 .venv 的
-- Python 3.12 + pytest），PATH 上的 python（conda 3.8 的舊 debugpy）和新版 matplotlib 不相容，
-- 停在中斷點時會丟 ImportError（interactive_bk）。找不到 Mason 的 debugpy 才退回 PATH 上的 python。
local mason_debugpy = vim.fn.stdpath("data") .. "/mason/packages/debugpy/venv/bin/python"
require "dap-python".setup(vim.fn.executable(mason_debugpy) == 1 and mason_debugpy or "python", {})
example_attach_config = {
  {
    name = "Attach remote (django [example])",
    type = "python",
    request = "attach",
    cwd = "${workspaceFolder}",
    mode = "remote",
    pathMappings = {
      {
        localRoot = '${workspaceFolder}',
        remoteRoot = '/usr/local/apache2/htdocs/mysite/'
      },
    },
    django = true,
    console = "internalConsole",
    connect = function()
      local host = vim.fn.input('Host [127.0.0.1]: ')
      host = host ~= '' and host or '127.0.0.1'
      local port = tonumber(vim.fn.input('Port [5678]: ')) or 5678
      return { host = host, port = port }
    end,
  }
}

local target_lang = "python"

Nvim.DAP.insert_dap_configs(target_lang, example_launch_config)
Nvim.DAP.insert_dap_configs(target_lang, example_attach_config)
Nvim.DAP.insert_dap_configs(target_lang, launch_config)
Nvim.DAP.insert_dap_configs(target_lang, attach_config)
