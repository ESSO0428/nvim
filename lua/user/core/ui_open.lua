-- vim.ui.open 的跨平台包裝（gx、Nvim.MarkDownTool.open_link 等都會用到）。
-- Linux（~/.config/nvim）與 Windows（dotfiles windows/localappdata/nvim）共用同一份檔案，改動時兩邊一起同步。
--
-- 只處理 http(s) 網址，依序：
--   1. 遠端 server 上有 reverse ssh tunnel（Nvim.vscode_remote.tunnel_port，只有 Linux 設定有）：
--      透過 tunnel 讓本機（Windows）開瀏覽器。
--   2. WSL 或原生 Windows：rundll32 url.dll,FileProtocolHandler <url>。網址以單一參數傳入，不經過
--      cmd.exe（內建的 Windows 實作是 cmd.exe /c start，網址中的 & 會被當成指令分隔；WSL 的
--      xdg-open 則常常沒有設定瀏覽器，exit 4）。成功時 exit 0（explorer.exe 開成功也回 1）。
--   3. 其他（一般 Linux 沒有 tunnel、檔案路徑、呼叫時指定 opt.cmd）：交給內建 vim.ui.open。
-- 全程用參數陣列執行，不經過本機 shell；送到 tunnel 另一端的指令會被 shell 執行，
-- 所以網址中會被 shell 解讀的字元先轉成 URL 編碼（網址仍然有效）。

local builtin_ui_open = vim.ui.open

local function url_safe_for_remote_shell(url)
  return (url:gsub("[\"'`$\\%c]", function(c)
    return ("%%%02X"):format(c:byte())
  end))
end

local function tunnel_port()
  local remote = _G.Nvim and Nvim.vscode_remote
  if remote and type(remote.tunnel_port) == "function" then
    return remote.tunnel_port()
  end
  return nil
end

local function tunnel_listening(port)
  local cmd = vim.fn.executable("ss") == 1 and { "ss", "-ltn" } or { "netstat", "-tuln" }
  local ok, result = pcall(function()
    return vim.system(cmd, { text = true }):wait(1000)
  end)
  return ok and result.code == 0 and (result.stdout or ""):find("127%.0%.0%.1:" .. port .. "%s") ~= nil
end

---@diagnostic disable-next-line: duplicate-set-field
vim.ui.open = function(path, opt)
  local is_url = type(path) == "string" and path:match("^https?://.+") ~= nil
  if not is_url or (opt and opt.cmd) then
    return builtin_ui_open(path, opt)
  end

  local is_windows = vim.fn.has("win32") == 1

  if not is_windows and vim.fn.executable("nc") == 1 then
    local port = tunnel_port()
    if port and tunnel_listening(port) then
      local payload = ('cmd.exe /C start "%s" > /dev/null 2>&1\n'):format(url_safe_for_remote_shell(path))
      return vim.system({ "nc", "-w", "1", "127.0.0.1", port }, { stdin = payload, text = true }), nil
    end
  end

  if is_windows or vim.fn.has("wsl") == 1 then
    local rundll32 = is_windows and "rundll32" or "rundll32.exe"
    if vim.fn.executable(rundll32) == 1 then
      return vim.system({ rundll32, "url.dll,FileProtocolHandler", path }, { text = true }), nil
    end
  end

  return builtin_ui_open(path, opt)
end
