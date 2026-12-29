-- tabline 切換：false 使用 lualine 版 tabline（user/core/tabline）；true 回到 bufferline.nvim + tabline.nvim。
-- 改完重開 nvim 生效。兩邊讀寫相同的 session 變數與同名指令，按鍵不必修改。
local use_bufferline = false
vim.g.user_use_bufferline = use_bufferline

return {
  {
    "akinsho/bufferline.nvim",
    enabled = use_bufferline,
    -- event = "VeryLazy", -- ★ 新增
    event = "User FileOpened",
    dependencies = {
      "ESSO0428/tabline.nvim",
      dependencies = { "fgheng/winbar.nvim", "nvim-lualine/lualine.nvim", "nvim-tree/nvim-web-devicons" },
      config = function()
        require("tabline").setup {
          enable = false,
          options = {
            show_tabs_always = true,
          },
        }
        vim.cmd [[
        set guioptions-=e " Use showtabline in gui vim
        set sessionoptions+=tabpages,globals " store tabpages and globals in session
      ]]
      end,
    },
    config = function()
      local ok_bufferline, bufferline = pcall(require, "bufferline")
      if not ok_bufferline then
        return
      end

      local builtin_bufferline = vim.deepcopy(Nvim.builtin.bufferline or {})

      local bufferline_options = vim.deepcopy(builtin_bufferline.options or {})

      -- 分組開關（lua/user/bufferline.lua）：關閉時不給 bufferline 分組設定
      if builtin_bufferline.groups_enabled == false then
        bufferline_options.groups = nil
      end

      -- 加入預設 ungrouped group。
      local ok_groups, groups = pcall(require, "bufferline.groups")

      if ok_groups
          and bufferline_options.groups
          and vim.islist(bufferline_options.groups.items) then
        local has_ungrouped =
            vim.iter(bufferline_options.groups.items):any(function(item)
              return item.name == "ungrouped"
            end)

        if not has_ungrouped then
          local ungrouped = groups.builtin.ungrouped:with({
            name = "ungrouped",
            separator = {
              style = groups.separator.pill,
            },
          })

          table.insert(
            bufferline_options.groups.items,
            ungrouped
          )
        end
      end

      local function install_bufferline_render_cache()
        local original = _G.nvim_bufferline

        if type(original) ~= "function" then
          vim.notify(
            "[bufferline] nvim_bufferline is unavailable",
            vim.log.levels.ERROR
          )
          return nil
        end

        -- 每個 generation / tabpage / active buffer
        -- 各保存一份完整 bufferline render 字串。
        local render_cache = {}
        local generation = 0

        -- resize 期間沿用最後一份成功 render。
        local resizing = false
        local resize_generation = 0
        local frozen_cache = nil

        -- 處理 bufferline 在 session 載入途中才 lazy-load 的情況。
        local session_loading =
            vim.g.session_loading == true

        local cache_group = vim.api.nvim_create_augroup(
          "BufferlineRenderCache",
          { clear = true }
        )

        local function make_cache_key()
          return table.concat({
            generation,
            vim.api.nvim_get_current_tabpage(),
            vim.api.nvim_get_current_buf(),
          }, ":")
        end

        local function redraw_tabline()
          vim.schedule(function()
            vim.cmd("redrawtabline")
          end)
        end

        local function invalidate_all(redraw)
          -- Session restore 期間會連續新增、刪除與切換 buffers。
          -- 此時不清 cache，也不喚醒昂貴的 bufferline renderer。
          if session_loading then
            return
          end

          generation = generation + 1
          render_cache = {}
          frozen_cache = nil

          if redraw then
            redraw_tabline()
          end
        end

        -- 這些事件會使所有 active-buffer 版本的 render 過期。
        --
        -- 不要加入 BufEnter：
        -- active buffer 已包含在 cache key 中，切換時應查找另一份 cache。
        --
        -- buffer 事件只在 listed buffer 時清 cache：bufferline 只顯示 listed buffers。
        -- nvim-scrollbar v2 每次切換 buffer 都會重建自己的 unlisted float buffer
        -- （BufFilePost / BufWipeout / FileType=scrollbar），不過濾的話每次切換都會清空
        -- cache，22 個 buffer 時每次切換約多花 40 ms 重新 render。
        vim.api.nvim_create_autocmd({
          "BufAdd",
          "BufDelete",
          "BufWipeout",
          "BufFilePost",
          "FileType",
        }, {
          group = cache_group,
          callback = function(args)
            local buf = args.buf
            if buf and vim.api.nvim_buf_is_valid(buf) and not vim.bo[buf].buflisted then
              return
            end
            invalidate_all(false)
          end,
        })

        -- 全域事件：args.buf 只是當下的 buffer（可能剛好是 unlisted float），不能拿來過濾。
        vim.api.nvim_create_autocmd({
          "ColorScheme",
          "TabNew",
          "TabClosed",
        }, {
          group = cache_group,
          callback = function()
            invalidate_all(false)
          end,
        })

        -- modified 狀態 false/true 切換時立即更新。
        -- unlisted buffer（scratch、浮動視窗等）不顯示在 bufferline，它的 modified 變化不必重算。
        vim.api.nvim_create_autocmd("BufModifiedSet", {
          group = cache_group,
          callback = function(args)
            if args.buf and vim.fn.getbufvar(args.buf, "&buflisted") == 0 then
              return
            end
            invalidate_all(true)
          end,
        })

        -- 只有啟用 bufferline diagnostics 時才監聽。
        if bufferline_options.diagnostics then
          vim.api.nvim_create_autocmd("DiagnosticChanged", {
            group = cache_group,
            callback = function()
              invalidate_all(true)
            end,
          })
        end

        -- Bufferline hover 狀態會影響最終 render。
        vim.api.nvim_create_autocmd("User", {
          group = cache_group,
          pattern = {
            "BufferLineHoverOver",
            "BufferLineHoverOut",
          },
          callback = function()
            invalidate_all(true)
          end,
        })

        -- resize 過程中不針對每個寬度重算。
        -- 停止 resize 120ms 後才清空並正式 render 一次。
        vim.api.nvim_create_autocmd({
          "VimResized",
          "WinResized",
        }, {
          group = cache_group,
          callback = function(args)
            -- 只有浮動視窗（fidget 進度、scrollbar 等）改變大小時不影響 tabline 寬度；
            -- 不過濾的話，進入 buffer 時 LSP 進度通知就會清空 cache。
            if args.event == "WinResized" then
              local any_normal = false
              for _, win in ipairs(vim.v.event.windows or {}) do
                if vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_config(win).relative == "" then
                  any_normal = true
                  break
                end
              end
              if not any_normal then
                return
              end
            end

            resizing = true
            resize_generation = resize_generation + 1

            local current_generation = resize_generation

            vim.defer_fn(function()
              if current_generation ~= resize_generation then
                return
              end

              resizing = false
              invalidate_all(true)
            end, 120)
          end,
        })

        -- Session manager 自訂載入事件。
        vim.api.nvim_create_autocmd("User", {
          group = cache_group,
          pattern = "SessionManagerLoadPre",
          callback = function()
            session_loading = true
          end,
        })

        vim.api.nvim_create_autocmd("User", {
          group = cache_group,
          pattern = "SessionManagerLoadPost",
          callback = function()
            session_loading = false
            invalidate_all(true)
          end,
        })

        _G.nvim_bufferline = function()
          -- Session 載入中完全不呼叫原始 renderer。
          if session_loading then
            return frozen_cache or ""
          end

          -- resize 期間沿用最近一次正確結果。
          if resizing and frozen_cache ~= nil then
            return frozen_cache
          end

          local key = make_cache_key()
          local cached = render_cache[key]

          if cached ~= nil then
            frozen_cache = cached
            return cached
          end

          local rendered = original()

          render_cache[key] = rendered
          frozen_cache = rendered

          return rendered
        end

        vim.api.nvim_create_user_command(
          "BufferlineCacheInvalidate",
          function()
            invalidate_all(true)
          end,
          {
            desc = "Invalidate and redraw bufferline render cache",
            force = true,
          }
        )

        -- 讓外層可以在 bufferline 內部狀態操作前清除 cache。
        return invalidate_all
      end

      -- 避免 bufferline 載入前先閃出預設 tabline。
      vim.opt.showtabline = 2

      bufferline.setup({
        highlights =
            vim.deepcopy(builtin_bufferline.highlights or {}),

        options = bufferline_options,

        -- 只交給 bufferline.setup 執行一次。
        on_config_done = builtin_bufferline.on_config_done,
      })

      -- 必須在 bufferline.setup 後載入；
      -- 此模組可能修改 bufferline/tabline 狀態。
      local ok_integrated, integrated_err =
          pcall(
            require,
            "user.integrated.bufferline.nvimTabline"
          )

      if not ok_integrated then
        vim.notify(
          ("Failed to load bufferline integration: %s")
          :format(integrated_err),
          vim.log.levels.WARN
        )
      end

      local ok_tabline, tabline =
          pcall(require, "tabline")

      if ok_tabline then
        local ok_session, session_err =
            pcall(tabline.on_session_load_post)

        if not ok_session then
          vim.notify(
            ("Failed to initialize tabline session state: %s")
            :format(session_err),
            vim.log.levels.WARN
          )
        end

        vim.o.tabline =
            "%!v:lua.nvim_bufferline()"
            .. " .. v:lua.require'tabline'.tabline_tabs()"
      else
        vim.o.tabline =
        "%!v:lua.nvim_bufferline()"
      end

      -- 必須在所有可能修改 _G.nvim_bufferline 的初始化之後安裝。
      local invalidate_bufferline_cache =
          install_bufferline_render_cache()

      if type(invalidate_bufferline_cache) ~= "function" then
        return
      end

      _G.BufferlineCacheInvalidate = function()
        invalidate_bufferline_cache(true)
      end

      -- BufferLineMovePrev / BufferLineMoveNext
      --
      -- 必須先失效，再呼叫原始操作：
      -- 原始 move() 內部會自行 refresh。
      if type(bufferline.move) == "function" then
        local original_move = bufferline.move

        bufferline.move = function(direction)
          invalidate_bufferline_cache(false)
          return original_move(direction)
        end
      end

      -- BufferLineSortByExtension
      -- BufferLineSortByDirectory
      -- BufferLineSortByRelativeDirectory
      -- BufferLineSortByTabs
      if type(bufferline.sort_by) == "function" then
        local original_sort_by = bufferline.sort_by

        bufferline.sort_by = function(sort_by)
          invalidate_bufferline_cache(false)
          return original_sort_by(sort_by)
        end
      end

      -- BufferLineTogglePin 與 group 操作。
      --
      -- 不同 bufferline 版本可能不直接暴露 bufferline.groups，
      -- 所以同時嘗試使用先前 require 的 groups module。
      local groups_module

      if type(bufferline.groups) == "table" then
        groups_module = bufferline.groups
      elseif ok_groups and type(groups) == "table" then
        groups_module = groups
      end

      if groups_module then
        if type(groups_module.toggle_pin) == "function" then
          local original_toggle_pin =
              groups_module.toggle_pin

          groups_module.toggle_pin = function(...)
            invalidate_bufferline_cache(false)
            return original_toggle_pin(...)
          end
        end

        if type(groups_module.action) == "function" then
          local original_group_action =
              groups_module.action

          groups_module.action = function(...)
            invalidate_bufferline_cache(false)
            return original_group_action(...)
          end
        end
      end
    end
  },
  {
    "nvim-lua/popup.nvim",
    -- event = "VeryLazy", -- 很多 plugin 依賴，但不必一開始就載
    event = "User FileOpened", -- 很多 plugin 依賴，但不必一開始就載
  },
  {
    "petertriho/nvim-scrollbar",
    -- event = "BufReadPost",
    event = "User FileOpened",
    config = function()
      require("scrollbar").setup({
        scrollbar = {
          show = true,
          thumb = {
            text = " ",
            highlight = { bg = "#928374" },
            hide_if_all_visible = true,
          },
        },
        marks = {
          Search = { highlight = { fg = "yellow" } },
          Misc = { highlight = { fg = "purple" } },
        },
      })
    end,
  },
  {
    "kevinhwang91/nvim-hlslens",
    event = "CmdlineEnter",
    config = function()
      require('hlslens').setup({})
    end
  },
  {
    "stevearc/dressing.nvim",
    event = "VeryLazy",
    opts = require("user.config.plugins.dressing").opt,
  },
  {
    "folke/trouble.nvim",
    -- event = "VeryLazy",
    cmd = "Trouble",
    config = function()
      require("user.trouble").setup()
    end
  },
  {
    "folke/edgy.nvim",
    event = "VeryLazy",
    init = function()
      vim.opt.laststatus = 3
      vim.opt.splitkeep = "screen"
    end,
    config = function()
      require("user.edgy").setup()
    end,
  },
  {
    "nvim-lualine/lualine.nvim",
    event = "VimEnter",
    config = function()
      vim.g.vim_pid = vim.fn.getpid()
      local icons = require("user.config.icons")
      local Path = require("plenary.path")
      local colors = {
        bg = "#202328",
        fg = "#bbc2cf",
        yellow = "#ECBE7B",
        cyan = "#008080",
        darkblue = "#081633",
        green = "#98be65",
        orange = "#FF8800",
        violet = "#a9a1e1",
        magenta = "#c678dd",
        purple = "#c678dd",
        blue = "#51afef",
        red = "#ec5f67",
      }
      local conditions = {
        buffer_not_empty = function()
          return vim.fn.empty(vim.fn.expand "%:t") ~= 1
        end,
        hide_in_width = function()
          return vim.o.columns > 100
        end,
      }

      local function read_pyvenv_prompt(dir)
        local cfg = tostring(Path:new(dir):joinpath("pyvenv.cfg"))
        local f = io.open(cfg, "r")
        if not f then
          return nil
        end
        for line in f:lines() do
          local key, value = line:match("^%s*(%w+)%s*=%s*(.+)%s*$")
          if key == "prompt" then
            f:close()
            return vim.trim(value)
          end
        end
        f:close()
        return nil
      end

      local function env_cleanup(venv)
        if string.find(venv, "/") then
          local final_venv = venv
          for w in venv:gmatch "([^/]+)" do
            final_venv = w
          end
          venv = final_venv
        end
        return venv
      end

      local function diff_source()
        local gitsigns = vim.b.gitsigns_status_dict
        if gitsigns then
          return {
            added = gitsigns.added,
            modified = gitsigns.changed,
            removed = gitsigns.removed,
          }
        end
      end

      local function list_null_ls(kind, filetype)
        local ok, sources = pcall(require, "null-ls.sources")
        if not ok then
          return {}
        end
        local items = sources.get_available(filetype, kind)
        local names = {}
        for _, source in ipairs(items) do
          table.insert(names, source.name)
        end
        return names
      end

      local components = {}
      components.diff = {
        "diff",
        source = diff_source,
        symbols = {
          added = icons.git.LineAdded .. " ",
          modified = icons.git.LineModified .. " ",
          removed = icons.git.LineRemoved .. " ",
        },
        padding = { left = 2, right = 1 },
        diff_color = {
          added = { fg = colors.green },
          modified = { fg = colors.yellow },
          removed = { fg = colors.red },
        },
      }

      components.python_env = {
        function()
          if vim.bo.filetype == "python" then
            local venv = os.getenv "CONDA_DEFAULT_ENV" or os.getenv "VIRTUAL_ENV"
            if os.getenv("VIRTUAL_ENV") and os.getenv("CONDA_DEFAULT_ENV") == "base" then
              venv = os.getenv("VIRTUAL_ENV")
            end
            if venv then
              local devicons = require("nvim-web-devicons")
              local py_icon = devicons.get_icon ".py"
              local venv_name = read_pyvenv_prompt(venv) or env_cleanup(venv)
              return string.format(" " .. (py_icon or "") .. " (%s)", venv_name)
            end
          end
          return ""
        end,
        color = { fg = colors.green },
        cond = conditions.hide_in_width,
      }

      components.diagnostics = {
        "diagnostics",
        sources = { "nvim_diagnostic" },
        symbols = {
          error = icons.diagnostics.BoldError .. " ",
          warn = icons.diagnostics.BoldWarning .. " ",
          info = icons.diagnostics.BoldInformation .. " ",
          hint = icons.diagnostics.BoldHint .. " ",
        },
      }

      components.lsp = {
        function()
          local buf_clients = vim.lsp.get_clients { bufnr = 0 }
          if #buf_clients == 0 then
            return "LSP Inactive"
          end

          local buf_ft = vim.bo.filetype
          local buf_client_names = {}
          local copilot_active = false

          for _, client in pairs(buf_clients) do
            if client.name ~= "null-ls" and client.name ~= "copilot" then
              table.insert(buf_client_names, client.name)
            end

            if client.name == "copilot" then
              copilot_active = true
            end
          end

          local formatters = list_null_ls("FORMATTER", buf_ft)
          vim.list_extend(buf_client_names, formatters)

          local linters = list_null_ls("DIAGNOSTICS", buf_ft)
          vim.list_extend(buf_client_names, linters)

          local unique_client_names = table.concat(buf_client_names, ", ")
          local language_servers = string.format("[%s]", unique_client_names)

          if copilot_active then
            language_servers = language_servers .. "%#SLCopilot#" .. " " .. icons.git.Octoface .. "%*"
          end

          return language_servers
        end,
        color = { gui = "bold" },
        cond = conditions.hide_in_width,
      }

      local function auto_check_markdown_links_status()
        local filetype = vim.bo.filetype
        if filetype == "markdown" or filetype == "markdown" then
          if vim.b.auto_check_markdown_links or vim.b.auto_check_markdown_links == nil then
            return " Auto Check Link: true"
          else
            return " Auto Check Link: false"
          end
        end
        return ""
      end

      local function narrow_status()
        if vim.b.narrow_mode == true then
          return " Narrowing: true"
        end
        return ""
      end

      local lualine = require("lualine")
      lualine.setup {
        options = {
          globalstatus = true,
          component_separators = { left = "", right = "" },
          section_separators = { left = "", right = "" },
          -- 新版 lualine 預設會用較積極的 refresh 機制，容易覆蓋 rainbow_csv
          -- 暫時接管 statusline 的提示；這裡排除 CursorMoved / CursorMovedI（游標每動一次就刷新）。
          -- refresh_time 是「事件佇列」的檢查間隔：事件只會排隊，等這個 timer 才真的刷新，
          -- 設成 1000 會讓所有事件刷新延遲最多 1 秒，所以維持預設 16ms。
          -- ModeChanged 必須保留，否則 normal/insert 切換要等 statusline 的 1 秒定時刷新。
          -- （rainbow_csv 接管 statusline 時由下方的 laststatus 暫停機制處理）
          refresh = {
            statusline = 1000,
            tabline = 1000,
            winbar = 1000,
            refresh_time = 16,
            events = {
              "WinEnter",
              "BufEnter",
              "BufWritePost",
              "SessionLoadPost",
              "FileChangedShellPost",
              "VimResized",
              "Filetype",
              "ModeChanged",
            },
          },
        },
        sections = {
          lualine_a = { { "mode" } },
          lualine_b = {},
          lualine_c = {
            components.diff,
            components.python_env,
            components.diagnostics,
            { "b:CURRENT_REPL" },
            { "b:jupyter_kernel" },
            { auto_check_markdown_links_status },
            { narrow_status },
          },
          lualine_x = {
            { 'vim.api.nvim_call_function("getcwd", {0})' },
            { "encoding" },
            { "fileformat" },
            { "filetype",                                 icon_only = false },
            components.lsp,
            {
              "pid",
              fmt = function()
                return "pid:" .. vim.g.vim_pid
              end,
            },
          },
          lualine_y = {},
          lualine_z = {},
        },
        tabline = (not use_bufferline) and require("user.core.tabline").lualine_tabline() or nil,
      }

      if not use_bufferline then
        require("user.core.tabline").setup()
      end

      -- 當其他功能把 laststatus 切成非 3 時，視為該功能暫時接管 statusline，
      -- 此時禁止 lualine 繼續覆寫 statusline；回到 3 再恢復刷新。
      local nvim_opts = require("lualine.utils.nvim_opts")
      if not nvim_opts._pause_on_special_laststatus_patched then
        local orig_set = nvim_opts.set
        nvim_opts.set = function(name, val, opts)
          if name == "statusline" and vim.o.laststatus ~= 3 then
            return
          end
          return orig_set(name, val, opts)
        end
        nvim_opts._pause_on_special_laststatus_patched = true
      end

      local pause_group = vim.api.nvim_create_augroup("LualinePauseOnSpecialLaststatus", { clear = true })
      vim.api.nvim_create_autocmd("OptionSet", {
        group = pause_group,
        pattern = "laststatus",
        callback = function()
          if tonumber(vim.v.option_new) == 3 then
            lualine.refresh({ scope = "window", place = { "statusline" }, force = true })
          end
        end,
      })
    end,
    dependencies = { "nvim-tree/nvim-web-devicons" },
  },
}
