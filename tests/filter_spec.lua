local Filter = require("trouble.filter")

describe("Current buffer filter", function()
  it("matches only the main buffer by filename or buffer ID", function()
    local buf = vim.api.nvim_get_current_buf()
    local ctx = { opts = {}, main = { buf = buf, filename = "main.lua" } }
    local filter = { buf = 0 }

    assert.is_true(Filter.is({ filename = "main.lua" }, filter, ctx))
    assert.is_true(Filter.is({ buf = buf, filename = "other.lua" }, filter, ctx))
    assert.is_false(Filter.is({ filename = "other.lua" }, filter, ctx))
  end)
end)

describe("Filetype filter", function()
  it("uses the live override before falling back to the target name after a wipe", function()
    local buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].filetype = "markdown"
    local item = require("trouble.item").new({ buf = buf, filename = "result.lua", source = "test" })
    local ctx = { opts = {} }
    assert.is_true(Filter.is(item, { ft = "markdown" }, ctx))
    vim.api.nvim_buf_delete(buf, { force = true })
    assert.is_true(Filter.is(item, { ft = { "lua", "vim" } }, ctx))
    assert.is_false(Filter.is(item, { ["not"] = { ft = "lua" } }, ctx))
    assert.is_false(Filter.is({ buf = buf }, { ft = "lua" }, ctx))
  end)
end)
