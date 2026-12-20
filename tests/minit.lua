-- Keep downloads outside the runtime path until the pinned checkout is ready.
-- CI already stages the same revisions, including the pure Lua assertion modules.
local root = vim.fn.getcwd()
local deps = root .. "/.tests/deps"
local staged = root .. "/.tests/data/nvim/lazy/"
local offline = vim.env.LAZY_OFFLINE == "1" or vim.env.LAZY_OFFLINE == "true"
vim.opt.runtimepath:prepend(root)

local function dependency(repo, revision, ci_path, source)
  if offline and vim.env.GITHUB_ACTIONS == "true" then
    assert(vim.fn.isdirectory(ci_path) == 1, "Missing staged dependency " .. repo)
    return ci_path
  end

  local path = deps .. "/" .. revision
  if vim.fn.isdirectory(path) == 1 then
    return path
  end
  assert(not offline, "Missing " .. repo .. ". Run once without LAZY_OFFLINE=1.")
  vim.fn.mkdir(deps, "p")
  local tmp = assert(vim.uv.fs_mkdtemp(deps .. "/fetch-XXXXXX"))
  local function git(...)
    local result = vim.system({ "git", "-C", tmp, ... }, { text = true }):wait(60000)
    assert(result.code == 0, result.stderr)
  end
  local ok, err = pcall(function()
    git("init", "-q")
    git("fetch", "--quiet", "--depth=1", "https://github.com/" .. repo .. ".git", revision)
    git("checkout", "--quiet", "--detach", revision)
    -- Match the rockspec layout so Neovim can load these modules from the
    -- runtime path directly, without installing LuaRocks or compiling Lua.
    if source then
      vim.fn.mkdir(tmp .. "/lua", "p")
      assert(vim.uv.fs_rename(tmp .. (source == "luassert" and "/src" or "/src/" .. source), tmp .. "/lua/" .. source))
    end
    local moved, reason = vim.uv.fs_rename(tmp, path)
    assert(moved or vim.fn.isdirectory(path) == 1, reason)
  end)
  if vim.fn.isdirectory(tmp) == 1 then
    vim.fn.delete(tmp, "rf")
  end
  assert(ok, err)
  return path
end

if arg[1] == "--docs" then
  vim.opt.runtimepath:prepend(
    dependency(
      "folke/lazy.nvim",
      "306a05526ada86a7b30af95c5cc81ffba93fef97",
      vim.fn.expand("~") .. "/projects/lazy.nvim"
    )
  )
  require("trouble.docs")
  return
end

local mini = dependency("nvim-mini/mini.test", "e0ef84ad615f8348f451ee29b1d220cb93f6946c", staged .. "mini.test")
local luassert =
  dependency("lunarmodules/luassert", "a1c4902b0528d90f04214e2f334a01c2fb747bce", staged .. "luassert", "luassert")
local say = dependency("lunarmodules/say", "06484f676e170e822a4b3ff936f8ab15b7541178", staged .. "luassert", "say")
vim.opt.runtimepath:prepend({ mini, luassert, say })
require("trouble").setup({})
local files = #arg > 0 and arg or vim.fn.globpath("tests", "**/*_spec.lua", true, true)
assert(#files > 0, "No Trouble specs found")
for _, file in ipairs(files) do
  assert(vim.fn.filereadable(file) == 1, "Test file not found: " .. file)
end

local test = require("mini.test")
test.setup({ collect = {
  find_files = function()
    return files
  end,
} })
_G.assert = require("luassert")
test.run()
