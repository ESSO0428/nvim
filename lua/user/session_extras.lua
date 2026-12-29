-- neovim-session-manager 的補強（lua/user/session.lua 在 setup 後載入）：
--   1. 存檔不關任何視窗：上游的 save_session 會先強制刪掉 neo-tree、terminal 等「無法還原」的 buffer，
--      改成靠 sessionoptions 拿掉 blank、terminal，讓 :mksession 自己略過這些視窗，
--      存完之後目前的 nvim 照常使用
--   2. 存檔前備份舊檔：sessions/backup/<session 檔名>/<時間>.vim，保留最近 KEEP_COUNT 份，
--      KEEP_DAYS 天內的也全部保留（兩個條件取聯集）；:SessionBackupRestore 挑時間點還原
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

--- 把目前的 session 檔複製進備份（內容與最新一份備份相同時略過）
local function backup(session_file)
  local current = read(session_file)
  if not current then
    return
  end
  local latest = list_backups(session_file)[1]
  if latest and read(latest) == current then
    return
  end
  vim.fn.mkdir(backup_dir(session_file), "p")
  local name = os.date("%Y%m%d-%H%M%S") .. ".vim"
  local target = vim.fs.joinpath(backup_dir(session_file), name)
  if target == latest then
    return -- 同一秒內存了兩次
  end
  local fd = io.open(target, "wb")
  if fd then
    fd:write(current)
    fd:close()
  end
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

function M.restore_backup()
  local session_file = current_session_file()
  if not session_file then
    return
  end
  local backups = list_backups(session_file)
  if #backups == 0 then
    vim.notify("No session backups for " .. vim.fs.basename(session_file), vim.log.levels.WARN)
    return
  end
  vim.ui.select(backups, {
    prompt = "Restore session backup",
    format_item = function(file)
      local y, mo, d, h, mi, s = vim.fs.basename(file):match("^(%d%d%d%d)(%d%d)(%d%d)%-(%d%d)(%d%d)(%d%d)")
      return y and ("%s-%s-%s %s:%s:%s"):format(y, mo, d, h, mi, s) or vim.fs.basename(file)
    end,
  }, function(choice)
    if not choice then
      return
    end
    -- 先備份目前的 session 檔，選錯也能再還原回來
    pcall(backup, session_file)
    local data = read(choice)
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
