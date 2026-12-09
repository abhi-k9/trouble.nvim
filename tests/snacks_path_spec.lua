local Snacks = require("trouble.sources.snacks")

describe("Snacks picker paths", function()
  it("resolves relative filenames against the result directory", function()
    -- An unused directory name keeps the picker root distinct from Neovim's cwd.
    local cwd = vim.fs.normalize(vim.fn.tempname())
    local result = { cwd = cwd, file = "src/shared.lua", pos = { 3, 0 } }
    assert.equals(cwd .. "/src/shared.lua", Snacks.item(result).filename)
    assert.equals("src/shared.lua", result.file)
  end)

  it("preserves absolute filenames and results without a directory", function()
    local path = vim.fs.normalize(vim.fn.tempname())
    assert.equals(path, Snacks.item({ cwd = vim.fn.getcwd(), file = path }).filename)
    assert.equals("src/shared.lua", Snacks.item({ file = "src/shared.lua" }).filename)
  end)
end)
