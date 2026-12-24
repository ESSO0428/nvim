local M = {}

function M.get_json_schemas()
  local ok, schemastore = pcall(require, "schemastore")
  if ok and schemastore.json and type(schemastore.json.schemas) == "function" then
    return schemastore.json.schemas()
  end

  return {}
end

function M.get_yaml_schemas()
  local ok, schemastore = pcall(require, "schemastore")
  if ok and schemastore.yaml and type(schemastore.yaml.schemas) == "function" then
    return schemastore.yaml.schemas()
  end

  return {}
end

function M.get_root(bufnr, markers)
  return vim.fs.root(bufnr, markers)
end

function M.find_git_ancestor_or_root(bufnr, markers)
  return M.get_root(bufnr, { ".git" }) or M.get_root(bufnr, markers)
end

function M.python_root_dir(bufnr, on_dir)
  local fname = vim.api.nvim_buf_get_name(bufnr)
  local markers = {
    "pyproject.toml",
    "setup.py",
    "setup.cfg",
    "requirements.txt",
    "Pipfile",
    "pyrightconfig.json",
    ".git",
  }

  local root = vim.fs.root(fname, markers)
  local excluded_paths = {
    vim.uv.os_homedir(),
    "/",
    "/tmp",
  }

  local function is_excluded(dir)
    if not dir then
      return false
    end

    dir = vim.fs.normalize(dir)
    for _, excluded in ipairs(excluded_paths) do
      if dir == vim.fs.normalize(excluded) then
        return true
      end
    end

    return false
  end

  if root and not is_excluded(root) then
    on_dir(root)
    return
  end

  on_dir(nil)
end

function M.php_root_dir(bufnr, on_dir)
  on_dir(M.find_git_ancestor_or_root(bufnr, { "composer.json", "index.php", "requirements.txt" }))
end

M.utils_exclude = {
  ".git",
  ".jj",
  ".github",
  ".gitlab",

  ".direnv",
  ".venv",
  "venv",
  ".env",
  "env",

  "node_modules",

  "__pycache__",
  ".pytest_cache",
  ".mypy_cache",
  ".ruff_cache",
  ".tox",
  ".nox",
  ".ipynb_checkpoints",

  "build",
  "dist",
  "target",

  "logs",
  "tmp",
  "temp",

  "data",
  "datasets",
  "outputs",
  "results",
  "checkpoints",
  "weights",
  "images",
  "imgs",
  "crops",
  "features",

  "artifacts",
  "cache",
  ".cache",
}

-- git 認定要忽略的目錄（相對於 root，不含結尾的 /）；root 不在 git repo 裡時回傳 nil。
-- 直接問 git，不自己解析 .gitignore：子目錄的 .gitignore、全域 core.excludesFile、
-- .git/info/exclude、`!` 例外都由 git 處理。--directory 讓整個被忽略的目錄只列一次、不展開。
-- 每個 root 只算一次（之後新增的被忽略目錄要重啟 Neovim / LSP 才會反映）。
-- LSP（after/lsp/basedpyright.lua）與 neotest（plugins/testing.lua）共用。
local git_ignored_cache = {}

---@param root string
---@return string[]|nil
function M.git_ignored_dirs(root)
  root = vim.fs.normalize(root)
  if git_ignored_cache[root] == nil then
    local ok, res = pcall(function()
      return vim.system({
        "git", "-C", root, "ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "-z",
      }, { text = true }):wait(10000)
    end)
    local dirs = false
    if ok and res.code == 0 then
      dirs = {}
      for _, path in ipairs(vim.split(res.stdout or "", "\0", { plain = true, trimempty = true })) do
        if path:sub(-1) == "/" then
          table.insert(dirs, path:sub(1, -2))
        end
      end
    end
    git_ignored_cache[root] = dirs
  end
  return git_ignored_cache[root] or nil
end

-- LSP 的 exclude（glob）：utils_exclude（任意深度）+ git 認定要忽略的目錄（相對於 root）
-- pyright 一旦設定 exclude 就不會套用自己的預設排除，所以 utils_exclude 一定要保留
---@param root string|nil LSP 的 root_dir；nil 時用 cwd
function M.get_lsp_exclude(root)
  local excludes = vim.tbl_map(function(path)
    return "**/" .. path
  end, M.utils_exclude)

  vim.list_extend(excludes, M.git_ignored_dirs(root or vim.fn.getcwd()) or {})

  return vim.fn.uniq(vim.fn.sort(excludes))
end

-- 哪些 LSP / language species 使用 glob-style exclude
local lsp_species_exclude = {
  python = true,
}

---@param species string
---@param root string|nil
function M.lsp_register_species_exclude(species, root)
  return lsp_species_exclude[species]
      and M.get_lsp_exclude(root)
      or M.utils_exclude
end

function M.filtered_typescript_definition(_, result, ctx)
  if result == nil or vim.tbl_isempty(result) then
    return nil
  end

  local client = ctx.client_id and vim.lsp.get_client_by_id(ctx.client_id) or nil
  local offset_encoding = client and client.offset_encoding or "utf-16"
  local nodejs_pattern1 = "node_modules/@types/.*/index.d.ts"
  local nodejs_pattern2 = "node_modules/%%40types/.*/index.d.ts"

  if vim.islist(result) then
    if #result == 1 then
      vim.lsp.util.jump_to_location(result[1], offset_encoding)
      return nil
    end

    local filtered_result = {}
    for _, value in pairs(result) do
      local uri = value.targetUri or value.uri
      if not (string.match(uri, nodejs_pattern1) or string.match(uri, nodejs_pattern2)) then
        table.insert(filtered_result, value)
      end
    end

    if #filtered_result == 1 then
      vim.lsp.util.jump_to_location(filtered_result[1], offset_encoding)
    elseif #filtered_result > 1 then
      local items = vim.lsp.util.locations_to_items(filtered_result, offset_encoding)
      vim.fn.setqflist({}, " ", { items = items })
      vim.cmd("copen")
    end

    return nil
  end

  vim.lsp.util.jump_to_location(result, offset_encoding)
  return nil
end

function M.get_inlay_hint_settings()
  return {
    includeInlayParameterNameHints = "all",
    includeInlayParameterNameHintsWhenArgumentMatchesName = true,
    includeInlayFunctionParameterTypeHints = true,
    includeInlayVariableTypeHints = true,
    includeInlayVariableTypeHintsWhenTypeMatchesName = true,
    includeInlayPropertyDeclarationTypeHints = true,
    includeInlayFunctionLikeReturnTypeHints = true,
    includeInlayEnumMemberValueHints = true,
  }
end

return M
