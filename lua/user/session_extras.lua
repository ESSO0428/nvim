-- neovim-session-manager 的補強（lua/user/session.lua 在 setup 後載入）：
--   1. 存檔不關任何視窗：上游的 save_session 會先強制刪掉 neo-tree、terminal 等「無法還原」的 buffer，
--      改成靠 sessionoptions 拿掉 blank、terminal，讓 :mksession 自己略過這些視窗，
--      存完之後目前的 nvim 照常使用
--   2. 存檔前備份舊檔：sessions/backup/<session 檔名>/<時間>.vim，保留最近 KEEP_COUNT 份，
--      KEEP_DAYS 天內的也全部保留（兩個條件取聯集）；:SessionBackupRestore 挑時間點還原。
--      備份以「節點」為單位：版面結構（開了哪些檔案、分頁與分割、分頁名稱）相同就是同一個節點，
--      每個節點只留一份（就地更新，位置與時間不變）；只差游標、捲動、視窗大小等不算新節點。
--      還原舊節點不會新增備份，清單不變，只有 ● 移動
--   3. 定時自動存檔：每 AUTOSAVE_MINUTES 分鐘與失焦（FocusLost）時，走上游的 autosave_session，
--      設定（autosave_last_session、ignore_dirs、ignore_not_normal）全部照舊；不顯示任何訊息
-- 載入時略過錯誤（摺疊、目錄不存在等）的部分在 lua/user/session.lua 的 utils.load_session。
local M = {}

local KEEP_COUNT = 10
local KEEP_DAYS = 7
local AUTOSAVE_MINUTES = 10

local uv = vim.uv or vim.loop
local config = require("session_manager.config")
local utils = require("session_manager.utils")

-- blank：沒有檔案的視窗（neo-tree、outline 等側欄）；terminal：終端機視窗。
-- 兩者都不存，:mksession 會直接略過這些視窗，不必在存檔前關掉它們
vim.opt.sessionoptions:remove({ "blank", "terminal" })

local function backup_dir(session_file)
  return vim.fs.joinpath(tostring(config.sessions_dir), "backup", vim.fs.basename(session_file))
end

---@return string[] 備份檔的完整路徑，新的在前
local function list_backups(session_file)
  local dir = backup_dir(session_file)
  local files = {}
  for name, kind in vim.fs.dir(dir) do
    if kind == "file" and name:match("%.vim$") then
      files[#files + 1] = vim.fs.joinpath(dir, name)
    end
  end
  -- 檔名是 YYYYmmdd-HHMMSS，字串排序就是時間順序
  table.sort(files, function(a, b)
    return a > b
  end)
  return files
end

local function prune(session_file)
  local limit = os.time() - KEEP_DAYS * 24 * 60 * 60
  for i, file in ipairs(list_backups(session_file)) do
    if i > KEEP_COUNT then
      local stat = uv.fs_stat(file)
      if not stat or stat.mtime.sec < limit then
        os.remove(file)
      end
    end
  end
end

local function read(file)
  local fd = io.open(file, "rb")
  if not fd then
    return nil
  end
  local data = fd:read("*a")
  fd:close()
  return data
end

--- 版面指紋（結構）：開了哪些檔案、分頁與分割的結構、各分頁的工作目錄與名稱。
--- 不算：游標、捲動、視窗大小、每個視窗顯示哪個檔、alternate buffer、摺疊、全域變數的順序
--- （wincmd t 也不算：mksession 依存檔當下的游標視窗決定要不要先跳回左上，與版面無關）
---@param text string session 檔內容
---@return {key: string, files: integer, tabs: string[]}
local function fingerprint(text)
  local files, layout, tabs = {}, {}, {}
  for line in text:gmatch("[^\n]+") do
    line = line:gsub("\r$", "")
    local path = line:match("^badd %+%d+ (.+)$")
    if path then
      files[#files + 1] = path
    elseif line:match("^tabnew") or line:match("^tabedit") or line == "tabrewind" or line == "tabnext"
        or line == "split" or line == "vsplit" or line:match("^wincmd [wWbp]$") or line:match("^tcd ") then
      layout[#layout + 1] = line
    else
      -- 分頁名稱（tabline 的 g:Tabline_session_data，Vim 雙引號字串裡的 JSON）
      local quoted = line:match('^let Tabline_session_data = "(.*)"$')
      if quoted then
        local ok, data = pcall(vim.json.decode, (quoted:gsub("\\(.)", "%1")))
        if ok and type(data) == "table" then
          for _, tab in ipairs(data) do
            tabs[#tabs + 1] = type(tab) == "table" and tostring(tab.name or "?") or "?"
          end
        end
      end
    end
  end
  table.sort(files)
  return {
    key = table.concat(files, "\n") .. "\0" .. table.concat(layout, "\n") .. "\0" .. table.concat(tabs, "\n"),
    files = #files,
    tabs = tabs,
  }
end

-- 備份檔的指紋快取（路徑 + 修改時間 -> 指紋），避免每次存檔重讀所有備份
local fingerprint_cache = {}

local function file_fingerprint(file)
  local stat = uv.fs_stat(file)
  local cache_key = file .. ":" .. (stat and (stat.mtime.sec .. "." .. stat.mtime.nsec) or "")
  local fp = fingerprint_cache[cache_key]
  if not fp then
    local text = read(file)
    fp = text and fingerprint(text) or nil
    fingerprint_cache[cache_key] = fp
  end
  return fp
end

--- 每個節點只留一份備份：指紋相同的備份只保留最新的那份，其他刪掉
local function squash(session_file)
  local seen = {}
  for _, file in ipairs(list_backups(session_file)) do
    local fp = file_fingerprint(file)
    if fp and seen[fp.key] then
      os.remove(file)
    elseif fp then
      seen[fp.key] = true
    end
  end
end

local function write(file, text)
  local fd = io.open(file, "wb")
  if not fd then
    return false
  end
  fd:write(text)
  fd:close()
  return true
end

--- 把目前的 session 檔存進備份。每個節點（指紋）在清單裡只出現一次：
--- 這個節點已經有備份時（不論新舊），就地更新那一份，檔名（＝清單中的位置與時間）不變；
--- 沒見過的節點才新增。來回切換節點時清單不變，只有 ● 移動
local function backup(session_file)
  local current = read(session_file)
  if not current then
    return
  end
  local key = fingerprint(current).key
  for _, file in ipairs(list_backups(session_file)) do
    local fp = file_fingerprint(file)
    if fp and fp.key == key then
      if read(file) ~= current then
        write(file, current)
      end
      squash(session_file) -- 合併舊的重複節點（例如加入這個功能之前留下的）
      prune(session_file)
      return
    end
  end
  vim.fn.mkdir(backup_dir(session_file), "p")
  -- 檔名用時間；同一秒內已有別的節點時往後順延，不能略過（會遺失這個狀態）
  local now, target = os.time(), nil
  repeat
    target = vim.fs.joinpath(backup_dir(session_file), os.date("%Y%m%d-%H%M%S", now) .. ".vim")
    now = now + 1
  until not uv.fs_stat(target)
  write(target, current)
  squash(session_file)
  prune(session_file)
end

--- 取代上游的 save_session：不刪 buffer，存檔前先備份
function utils.save_session(filename)
  vim.fn.mkdir(tostring(config.sessions_dir), "p")
  -- 與上游相同：清掉啟動參數，避免下次載入時重新開啟
  if vim.fn.argc() > 0 then
    vim.cmd("%argdel")
  end
  utils.active_session_filename = filename
  pcall(backup, filename)
  vim.api.nvim_exec_autocmds("User", { pattern = "SessionSavePre" })
  vim.cmd("mksession! " .. vim.fn.fnameescape(filename))
  vim.api.nvim_exec_autocmds("User", { pattern = "SessionSavePost" })
end

---------------------------------------------------------------------------
-- 定時自動存檔
---------------------------------------------------------------------------

local function quiet_autosave()
  -- session 載入中、命令列或 cmdwin 裡不存（避免打斷輸入）
  if vim.g.SessionLoad == 1 or vim.g.session_loading == true or utils.session_loading then
    return
  end
  local mode = vim.api.nvim_get_mode().mode
  if mode:sub(1, 1) == "c" or mode:find("o", 1, true) or vim.fn.getcmdwintype() ~= "" then
    return
  end
  local ok, err = pcall(require("session_manager").autosave_session)
  if not ok then
    vim.notify("Session autosave failed: " .. tostring(err), vim.log.levels.WARN)
  end
end

local timer = uv.new_timer()
if timer then
  local interval = AUTOSAVE_MINUTES * 60 * 1000
  timer:start(interval, interval, vim.schedule_wrap(quiet_autosave))
end
vim.api.nvim_create_autocmd("FocusLost", {
  group = vim.api.nvim_create_augroup("UserSessionAutosave", { clear = true }),
  callback = quiet_autosave,
})

---------------------------------------------------------------------------
-- 還原備份
---------------------------------------------------------------------------

--- 目前的 session 檔：已載入的 session，沒有就用目前目錄對應的檔案
local function current_session_file()
  if utils.active_session_filename then
    return utils.active_session_filename
  end
  local cwd = uv.cwd()
  return cwd and config.dir_to_session_filename(cwd).filename or nil
end

local function format_time(file)
  local y, mo, d, h, mi, sec = vim.fs.basename(file):match("^(%d%d%d%d)(%d%d)(%d%d)%-(%d%d)(%d%d)(%d%d)")
  return y and ("%s-%s-%s %s:%s:%s"):format(y, mo, d, h, mi, sec) or vim.fs.basename(file)
end

local function summary(fp)
  if not fp then
    return ""
  end
  local text = fp.files .. " files"
  if #fp.tabs > 0 then
    text = text .. " · " .. table.concat(fp.tabs, " / ")
  end
  return text
end

--- 列出備份（每一份是一個節點），標示目前所在的節點：與目前 session 指紋相同的那一份；
--- 都不同時，最上面多一行「目前（尚未備份）」
function M.restore_backup()
  local session_file = current_session_file()
  if not session_file then
    return
  end
  -- 已載入這個 session 時先存一次，讓「目前」是最新的狀態（沒有載入 session 時不存，避免建立或蓋掉 session）
  if utils.active_session_filename == session_file then
    pcall(utils.save_session, session_file)
  end
  local backups = list_backups(session_file)
  if #backups == 0 then
    vim.notify("No session backups for " .. vim.fs.basename(session_file), vim.log.levels.WARN)
    return
  end

  local current_text = read(session_file)
  local current_fp = current_text and fingerprint(current_text) or nil
  local items, current_index = {}, nil
  for _, file in ipairs(backups) do
    local fp = file_fingerprint(file)
    items[#items + 1] = { file = file, fp = fp }
    if not current_index and current_fp and fp and fp.key == current_fp.key then
      current_index = #items
    end
  end
  if current_fp and not current_index then
    table.insert(items, 1, { fp = current_fp, unsaved = true })
    current_index = 1
  end

  vim.ui.select(items, {
    prompt = "Restore session backup (● = current)",
    format_item = function(item)
      local mark = item == items[current_index] and "● " or "  "
      local time = item.unsaved and "current (not backed up)" or format_time(item.file)
      return ("%s%-23s  %s"):format(mark, time, summary(item.fp))
    end,
  }, function(choice)
    if not choice or choice.unsaved then
      return
    end
    -- 先讀出選中的備份：接著備份目前的 session 檔時，同一個節點的備份會被覆寫
    local data = read(choice.file)
    -- 先備份目前的 session 檔，選錯也能再還原回來
    pcall(backup, session_file)
    local fd = data and io.open(session_file, "wb")
    if not fd then
      vim.notify("Cannot write " .. session_file, vim.log.levels.ERROR)
      return
    end
    fd:write(data)
    fd:close()
    utils.load_session(session_file, false)
  end)
end

vim.api.nvim_create_user_command("SessionBackupRestore", M.restore_backup, {
  desc = "Pick a backup of the current session and load it",
  force = true,
})

return M
