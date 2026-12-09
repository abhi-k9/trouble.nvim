#!/usr/bin/env -S nvim -l

-- Keep the test runner's plugins and state in the checkout so the suite can
-- run independently of the developer's usual Neovim configuration.
vim.env.LAZY_STDPATH = ".tests"
vim.env.LAZY_PATH = vim.fs.normalize("~/projects/lazy.nvim")

if vim.fn.isdirectory(vim.env.LAZY_PATH) == 1 then
  loadfile(vim.env.LAZY_PATH .. "/bootstrap.lua")()
else
  load(vim.fn.system("curl -s https://raw.githubusercontent.com/folke/lazy.nvim/main/bootstrap.lua"), "bootstrap.lua")()
end

-- Load this checkout as the plugin under test. scripts/test passes --minitest
-- to select the runner, followed by any individual spec paths.
require("lazy.minit").setup({
  spec = {
    { dir = vim.uv.cwd(), opts = {} },
  },
})
