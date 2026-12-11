-- VS Code 整合（:Code / :Rcode）。Linux（~/.config/nvim）與 Windows（dotfiles windows/localappdata/nvim）
-- 共用同一份檔案，改動時兩邊一起同步。
--   Linux / WSL：:Code 能在本機跑 code 就跑，否則走 :Rcode（遠端 server → Windows VS Code Remote-SSH）。
--   原生 Windows：VS Code 就在本機，:Code 一律本機開啟；:Rcode 不適用。
-- Windows 的 code 是 code.cmd，會經過 cmd.exe（一行最多 8191 字元，超過會出現
-- "The command line is too long."），所以檔案很多時分成多次呼叫，每次都帶同一個資料夾，
-- VS Code 會沿用已開啟該資料夾的視窗。
-- 每次執行都把指令與結果寫入 M.log_file（只保留最近一次），通知最後附上路徑。
local M = {}
M.host = vim.g.host

-- Linux：~/.local/state/nvim/vscode.log；Windows：%LOCALAPPDATA%\nvim-data\vscode.log
M.log_file = vim.fs.joinpath(vim.fn.stdpath("log"), "vscode.log")

--- Overwrite the log with a header line and `body`
---@param title string
---@param body string
local function write_log(title, body)
  vim.fn.mkdir(vim.fs.dirname(M.log_file), "p")
  local f = io.open(M.log_file, "w")
  if f then
    f:write(("# %s %s\n"):format(title, os.date("%Y-%m-%d %H:%M:%S")), body, "\n")
    f:close()
  end
end

--- Append lines to the log; each line is prefixed with `# `（貼到 PowerShell 時是註解）
---@param text string
local function append_log(text)
  local f = io.open(M.log_file, "a")
  if f then
    for _, line in ipairs(vim.split(vim.trim(text), "\n", { plain = true })) do
      f:write("# ", line, "\n")
    end
    f:close()
  end
end

local function notify(msg, level)
  vim.notify(msg .. "\n詳見: " .. M.log_file, level)
end

local function is_windows()
  return vim.fn.has("win32") == 1
end

-- 每次 code 呼叫的長度上限（cmd.exe 8191，code.cmd 展開時還會加上安裝路徑，留餘裕）
M.cmd_limit = 7000

--- Split already-quoted targets so that `prefix` + each batch stays under M.cmd_limit
---@param prefix_len integer
---@param items string[]
---@return string[][]
local function split_batches(prefix_len, items)
  local batches, cur, len = {}, {}, prefix_len
  for _, item in ipairs(items) do
    if #cur > 0 and len + 1 + #item > M.cmd_limit then
      table.insert(batches, cur)
      cur, len = {}, prefix_len
    end
    table.insert(cur, item)
    len = len + 1 + #item
  end
  if #cur > 0 then
    table.insert(batches, cur)
  end
  return batches
end

function M.encodeHostname(jsonHost)
  local hexHostname = ""
  for i = 1, #jsonHost do
    local byte = string.byte(jsonHost, i)
    hexHostname = hexHostname .. string.format("%02x", byte)
  end
  return hexHostname
end

function M.is_match_exclude_hostname(hostname)
  local is_match_exclude_hostname_bool = vim.fn.index(
    { "YourVscodeReomoteServerName", "" }
    , hostname) ~= -1 and 1 or -1
  return is_match_exclude_hostname_bool
end

--- Quote an argument for PowerShell (single quotes, `'` doubled) when needed
local function ps_quote(arg)
  if arg:find("[%s'`\"$&|;(){}<>,@#]") then
    return "'" .. arg:gsub("'", "''") .. "'"
  end
  return arg
end

--- Collect `file:line:col` targets.
--- nil / "" -> all listed file buffers (current buffer first, with cursor position)
--- "%"      -> current buffer
--- other    -> given file, with the current cursor position
---@param file string|nil
---@return string[]
local function collect_targets(file)
  local location = vim.api.nvim_win_get_cursor(0)
  local function with_pos(name)
    return name .. ":" .. location[1] .. ":" .. location[2] + 1
  end

  local targets = {}
  if file == "" or file == nil then
    local current = vim.api.nvim_get_current_buf()
    for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
      local name = vim.api.nvim_buf_get_name(buffer)
      -- skip unnamed / special buffers (terminal, scratch, help...)
      if vim.api.nvim_buf_is_valid(buffer) and vim.bo[buffer].buflisted
          and vim.bo[buffer].buftype == "" and name ~= "" then
        if buffer == current then
          table.insert(targets, 1, with_pos(name))
        else
          table.insert(targets, name)
        end
      end
    end
  elseif file == "%" then
    local name = vim.fn.expand("%:p")
    if name ~= "" then
      table.insert(targets, with_pos(name))
    end
  else
    table.insert(targets, with_pos(file))
  end
  return targets
end

--- Can `code` on this machine open the files in the user's VS Code?
---@return boolean ok, string reason
function M.can_run_code_locally()
  -- 原生 Windows：VS Code 就在本機
  if is_windows() then
    return vim.fn.executable("code") == 1, "windows"
  end
  -- VS Code 整合終端機（含 Remote-SSH）：code 會送回目前視窗
  -- 需確認 socket 還在，tmux 會保留 VS Code 關掉後已失效的變數
  local ipc = vim.env.VSCODE_IPC_HOOK_CLI
  if ipc and ipc ~= "" and (vim.uv or vim.loop).fs_stat(ipc) then
    return true, "vscode-terminal"
  end
  -- WSL，且 code 是 Windows VS Code 的 shim（interop 正常）
  if vim.fn.has("wsl") == 1 and vim.fn.exepath("code"):find("^/mnt/") then
    return true, "wsl"
  end
  return false, "remote"
end

-- :Code 自動判斷：能在本機直接跑 code 就跑，否則走 :Rcode（遠端 server → Windows VS Code Remote-SSH）
-- files_only（:Code! / :Rcode!）：不帶資料夾，只開檔案，用 -r 開在最近使用的 VS Code 視窗
-- （通常拿來在沒有工作區的閱讀用視窗看幾個 .md；不會改動目標視窗的工作區）
---@param file string|nil
---@param files_only boolean|nil
function _G.code(file, files_only)
  if M.can_run_code_locally() then
    return M.code_local(file, files_only)
  end
  return _G.rcode(file, files_only)
end

local function no_files(title)
  vim.notify(title .. ": 沒有可開啟的檔案", vim.log.levels.WARN)
end

function M.code_local(file, files_only)
  local title = files_only and "Code!" or "Code"
  local targets = collect_targets(file)
  if files_only and #targets == 0 then
    return no_files(title)
  end

  local cwd = vim.fn.getcwd()
  if not cwd:find("/$") and not cwd:find("\\$") then
    cwd = cwd .. "/"
  end

  -- cmds: 實際執行的參數陣列；shown: 寫進 log 的指令
  local cmds, shown = {}, {}
  if is_windows() then
    -- code 是 code.cmd，交給 pwsh 執行；'shellslash' 時 shellescape() 是 POSIX 的 '\'' 寫法，
    -- PowerShell 不認得，改用 ps_quote。每批各開一個 pwsh（全部塞進同一個 -Command 可能超過
    -- CreateProcess 的 32767 字元上限）。
    local pwsh = vim.fn.executable("pwsh") == 1 and "pwsh" or "powershell"
    local quoted = vim.tbl_map(ps_quote, targets)
    local prefix = files_only and "code -r -g" or ("code -g " .. ps_quote(cwd))
    for _, batch in ipairs(#quoted > 0 and split_batches(#prefix, quoted) or { {} }) do
      local stmt = prefix .. (#batch > 0 and (" " .. table.concat(batch, " ")) or "")
      table.insert(cmds, { pwsh, "-NoProfile", "-NonInteractive", "-Command", stmt })
      table.insert(shown, stmt)
    end
  else
    -- 參數陣列直接執行，不經過 shell
    local base = files_only and { "code", "-r", "-g" } or { "code", "-g", cwd }
    for _, batch in ipairs(#targets > 0 and split_batches(#table.concat(base, " "), targets) or { {} }) do
      local argv = vim.list_extend(vim.deepcopy(base), batch)
      table.insert(cmds, argv)
      table.insert(shown, table.concat(vim.tbl_map(function(a) return vim.fn.shellescape(a) end, argv), " "))
    end
  end

  write_log(title, table.concat(shown, "\n"))

  -- 依序執行，任何一批失敗就停止
  local function run(i)
    if i > #cmds then
      append_log(("結果: 成功（%d 次呼叫）"):format(#cmds))
      return notify(("%s: 已開啟 VS Code（%d 個檔案%s）"):format(title, #targets, files_only and "，不開工作區" or ""))
    end
    local ok, err = pcall(vim.system, cmds[i], { text = true }, vim.schedule_wrap(function(res)
      if res.code ~= 0 then
        append_log(("結果: 第 %d/%d 次呼叫失敗（exit %d）\n%s\n%s"):format(
          i, #cmds, res.code, res.stdout or "", res.stderr or ""))
        return notify(title .. ": 執行失敗（exit " .. res.code .. "）", vim.log.levels.ERROR)
      end
      run(i + 1)
    end))
    if not ok then
      append_log("結果: 無法執行\n" .. tostring(err))
      notify(title .. ": 無法執行 code", vim.log.levels.ERROR)
    end
  end
  run(1)
end

-- ------------------------------------------------------------------
-- Reverse ssh tunnel
-- port 由 Nvim.vscode_remote.tunnel_port() 查（~/.ssh/rssh_tunnel.d/<本機 IP>，或舊的 ~/.rssh_tunnel）
-- WSL 端是 `ncat -l --keep-open <port> -e /bin/sh`（reverse-ssh-tunnel-manager）
-- sh 的輸出會沿同一條連線傳回來，所以可以「送指令到 WSL 並拿回結果」
-- ------------------------------------------------------------------
local function sh_quote(s)
  return "'" .. s:gsub("'", [['\'']]) .. "'"
end

---@return string|nil port, string|nil err
function M.tunnel_port()
  local port, source = Nvim.vscode_remote.tunnel_port()
  if not source then
    return nil, "找不到 tunnel port（請先在 WSL 執行 reverse-ssh-tunnel-manager）"
  end
  if not port then
    return nil, source .. " 沒有 port（tunnel 已關閉？）"
  end
  if vim.fn.executable("nc") == 0 then
    return nil, "這台 server 沒有 nc"
  end
  return port
end

--- Run a shell command on the WSL side through the tunnel; cb(stdout) runs on the main loop
---@param remote_cmd string
---@param cb fun(out: string)
---@return boolean started, string|nil err
function M.tunnel_exec(remote_cmd, cb)
  local port, err = M.tunnel_port()
  if not port then
    return false, err
  end
  -- keep stdin open until the WSL side answers and closes; the echo loop ends via SIGPIPE once nc exits
  local script = [[(printf '%s\nexit\n' "$1"; i=0; while [ $i -lt 40 ]; do sleep 0.2; echo; i=$((i+1)); done) | nc -w 10 127.0.0.1 "$2"]]
  vim.system({ "sh", "-c", script, "sh", remote_cmd, port }, { text = true, timeout = 20000 },
    vim.schedule_wrap(function(res)
      cb(res.stdout or "")
    end))
  return true
end

--- :Rcode! 的指令：不開遠端資料夾，用 --file-uri 指定遠端檔案，-r 開在最近使用的視窗
---@param hexHost string
---@param targets string[] `path:line:col`
---@param cont string 參數之間的分隔（" " 或 PowerShell 的 " `\n"）
---@return string[]
function M.rcode_files_only_stmts(hexHost, targets, cont)
  local items = {}
  for _, target in ipairs(targets) do
    local path = target:gsub("[^%w%-%._~/:]", function(c)
      return ("%%%02X"):format(c:byte())
    end)
    table.insert(items, "--file-uri " .. ps_quote("vscode-remote://ssh-remote+" .. hexHost .. path))
  end
  local prefix = "code -r -g"
  local stmts = {}
  for _, batch in ipairs(split_batches(#prefix, items)) do
    table.insert(stmts, prefix .. cont .. table.concat(batch, cont))
  end
  return stmts
end

-- 與 `vscode remote ssh` 集成
-- 取得如範例的指令: `code --remote ssh-remote+LabServerDP`
-- hostname 由 GetServerHostName() 查 ~/.ssh/host_names.d/<本機 IP>（或舊的 ~/.ssh/host_names）
-- ---
-- 有 reverse ssh tunnel 時，直接請 WSL 呼叫 powershell.exe 在 Windows 開啟 VS Code；
-- 指令一律寫入 M.log_file；沒有 tunnel 或執行失敗時，從 log 複製指令貼到 PowerShell。
-- 設 `vim.g.rcode_via_tunnel = false` 可停用自動執行。
-- ---
-- 特別注意 `vim.g.host` 若使用範例的 `YourVscodeReomoteServerName` 會被視為排除對象
-- 找不到 `hostname` 或是 `hostname` 為排除對象，則會報錯提醒如何更新 `hostname`
---@param file string | nil
---@param files_only boolean|nil 見 _G.code
function _G.rcode(file, files_only)
  local title = files_only and "Rcode!" or "Rcode"
  if is_windows() then
    vim.notify("Rcode 用在遠端 server（透過 tunnel 開 Windows 的 VS Code Remote-SSH）；Windows 本機請用 :Code",
      vim.log.levels.WARN)
    return
  end

  local host = GetServerHostName(M.host)
  M.host = host

  local targets = collect_targets(file)
  if files_only and #targets == 0 then
    return no_files(title)
  end
  -- 結尾一定要有 `/`：VS Code 依副檔名猜測檔案或資料夾（官方文件），
  -- 沒有 `/` 時像 project.v2 這種資料夾會被當成檔案
  local cwd = vim.fn.getcwd()
  if not cwd:find("/$") then
    cwd = cwd .. "/"
  end

  if M.is_match_exclude_hostname(M.host) == 1 then
    write_log(title, "")
    append_log("Failed : Not found usefull hostname\n" ..
      "Use left command to Update hostname from Windows PC sshconfig to current Server :UpdateRegisterHostHameFromLocal\n"
      ..
      "P.S. : Check local open reverse ssh port to current remote server")
    return notify(title .. ": 找不到這台 server 的 hostname，請執行 :UpdateRegisterHostHameFromLocal",
      vim.log.levels.ERROR)
  end

  -- 将主机名转换为 JSON 格式，再转换为十六进制编码
  local jsonHost = '{"hostName":"' .. M.host .. '"}'
  local hexHost = M.encodeHostname(jsonHost)
  local remote = "code --remote ssh-remote+" .. hexHost
  local quoted = {}
  for _, target in ipairs(targets) do
    table.insert(quoted, ps_quote(target))
  end

  -- 一次呼叫：開啟資料夾並跳到檔案位置
  -- vim.g.rcode_two_step = true：改回舊的兩段式（先開資料夾，再開檔案），給冷啟動開錯視窗時用
  local two_step = vim.g.rcode_two_step == true and #quoted > 0
  -- 檔案多時分批：每批一次 code 呼叫（同一個資料夾，沿用同一個視窗），避免超過 cmd.exe 上限
  local batches = split_batches(#(remote .. " " .. ps_quote(cwd) .. " -g"), quoted)
  local function build(cont)
    if files_only then
      return M.rcode_files_only_stmts(hexHost, targets, cont)
    end
    local open_dir = remote .. cont .. ps_quote(cwd)
    if #quoted == 0 then
      return { open_dir }
    end
    local stmts = two_step and { open_dir } or {}
    for _, batch in ipairs(batches) do
      table.insert(stmts, open_dir .. cont .. "-g" .. cont .. table.concat(batch, cont))
    end
    return stmts
  end

  -- copy/paste form (multi-line with PowerShell backtick continuation)
  write_log(title, table.concat(build(" `\n"), "; `\n"))
  local function manual(reason)
    append_log("結果: " .. reason .. "，請把上面的指令貼到 PowerShell")
    notify(title .. ": " .. reason .. "，請從 log 複製指令貼到 PowerShell", vim.log.levels.WARN)
  end

  if vim.g.rcode_via_tunnel == false then
    return manual("vim.g.rcode_via_tunnel = false")
  end

  -- one-line form for `powershell.exe -Command`：每批各開一個 powershell.exe（全部放進同一個 -Command
  -- 可能超過 CreateProcess 的 32767 字元上限），用 && 依序執行
  local runs = vim.tbl_map(function(stmt)
    return "powershell.exe -NoProfile -NonInteractive -Command " .. sh_quote(stmt) .. " >/dev/null 2>&1"
  end, build(" "))
  -- cd /mnt/c: powershell.exe refuses a Linux cwd (UNC path warning)
  local wsl_cmd = "cd /mnt/c 2>/dev/null; " .. table.concat(runs, " && ") .. "; echo RCODE_EXIT=$?"

  local started, err = M.tunnel_exec(wsl_cmd, function(out)
    local exit_code = out:match("RCODE_EXIT=(%d+)")
    if exit_code == "0" then
      append_log(("結果: 成功（%s，%d 次呼叫）"):format(M.host, #runs))
      notify(title .. ": 已在 Windows 開啟 VS Code（" .. M.host .. "）")
    else
      manual("無法透過 tunnel 執行 PowerShell（"
        .. (exit_code and ("exit " .. exit_code) or "tunnel 沒有回應") .. "）")
    end
  end)
  if started then
    vim.notify(title .. ": 透過 tunnel 在 Windows 開啟 VS Code 中…")
  else
    manual(err or "無法使用 tunnel")
  end
end

-- 登錄這台 server 對應的 Windows ssh config Host 別名（:UpdateRegisterHostHameFromLocal）
-- 透過 tunnel 請 WSL 執行 `vscode-remote-host-sync --lookup <本機 IP...>`，答案沿同一條連線傳回，
-- 再寫入本機 ~/.ssh/host_names.d/<IP>。不需要從 Windows ssh 回來，所以跳板機也能用。
M.remote_sync_cmd = '"$HOME/bin/vscode-remote-host-sync"'

function M.register_host_from_local()
  local vr = Nvim.vscode_remote
  local function err(msg)
    vim.notify("UpdateRegisterHostHameFromLocal: " .. msg, vim.log.levels.ERROR)
  end

  local current, current_ip = vr.lookup_host()
  if current then
    local choice = vim.fn.confirm(
      ("目前登錄：%s（%s）\n要從 Windows ssh config 重新取得嗎？"):format(current, current_ip), "&Yes\n&No", 2)
    if choice ~= 1 then return end
  end

  local ips = vr.local_ipv4s()
  if #ips == 0 then
    return err("取不到本機 IP")
  end

  local remote_cmd = M.remote_sync_cmd .. " --lookup " .. table.concat(ips, " ") .. " 2>&1"
  local started, tunnel_err = M.tunnel_exec(remote_cmd, function(out)
    local ip, host
    for line in out:gmatch("[^\r\n]+") do
      local a, b = line:match("^(%d+%.%d+%.%d+%.%d+)%s+([%w._-]+)%s*$")
      if a and vim.tbl_contains(ips, a) then
        ip, host = a, b
        break
      end
    end
    if not host then
      local detail = vim.trim(out) ~= "" and ("\nWSL 回應：" .. vim.trim(out)) or ""
      return err("Windows ssh config 裡沒有 HostName 等於 " .. table.concat(ips, " / ") .. " 的 Host，"
        .. "或 tunnel 沒有回應（WSL 需有 ~/bin/vscode-remote-host-sync）。"
        .. "也可以在 WSL 手動執行：vscode-remote-host-sync <Host>" .. detail)
    end

    local dir = vr.host_names_dir
    vim.fn.mkdir(dir, "p")
    local target = dir .. "/" .. ip
    local tmp = ("%s.tmp.%d"):format(target, vim.fn.getpid())
    if vim.fn.writefile({ host }, tmp) ~= 0 then
      return err("無法寫入 " .. tmp)
    end
    local ok, rename_err = (vim.uv or vim.loop).fs_rename(tmp, target)
    if not ok then
      os.remove(tmp)
      return err("無法寫入 " .. target .. "：" .. tostring(rename_err))
    end
    vim.g.host, M.host = host, host
    vim.notify(("UpdateRegisterHostHameFromLocal: 已登錄 %s → %s"):format(ip, host))
  end)
  if not started then
    return err(tunnel_err)
  end
  vim.notify("UpdateRegisterHostHameFromLocal: 透過 tunnel 查詢中（" .. table.concat(ips, ", ") .. "）…")
end

return M
