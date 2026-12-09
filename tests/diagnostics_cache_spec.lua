local Diagnostics = require("trouble.sources.diagnostics")
local Item = require("trouble.item")

describe("diagnostics cache", function()
  local buf, first, second
  local add_id = Item.add_id
  before_each(function()
    vim.api.nvim_create_augroup("trouble.diagnostics", { clear = true })
    buf = vim.api.nvim_create_buf(false, true)
    first = vim.api.nvim_create_namespace("trouble.test.diagnostics.first")
    second = vim.api.nvim_create_namespace("trouble.test.diagnostics.second")
  end)
  after_each(function()
    Item.add_id = add_id
    vim.diagnostic.reset(first, buf)
    vim.diagnostic.reset(second, buf)
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  it("visits each diagnostic once when assigning initial IDs", function()
    local diagnostics = {}
    for index = 1, 1000 do
      diagnostics[index] = { lnum = 0, col = 0, code = index, message = "test" }
    end
    vim.diagnostic.set(first, buf, diagnostics)
    -- Count items processed across all add_id calls. Reprocessing an expanding
    -- batch would produce the right IDs while doing quadratic work.
    local visits = 0
    Item.add_id = function(items, fields)
      if items[1] and items[1].buf == buf then
        visits = visits + #items
      end
      return add_id(items, fields)
    end
    Diagnostics.setup()
    assert.equals(1000, visits)
  end)

  it("keeps IDs across namespace updates in buffer and workspace results", function()
    local function ids(filter)
      local result = {}
      Diagnostics.get(function(items)
        for _, item in ipairs(items) do
          if item.buf == buf then
            assert.is_string(item.id)
            assert.is_nil(result[item.code])
            result[item.code] = item.id
          end
        end
      end, { opts = { filter = filter } })
      return result
    end
    local a = { { lnum = 0, col = 0, code = "A", message = "first" } }
    local b = { { lnum = 0, col = 0, code = "B", message = "second" } }
    vim.diagnostic.set(first, buf, a)
    vim.diagnostic.set(second, buf, b)
    Diagnostics.setup()
    local initial = ids({ buf = buf })
    assert.is_string(initial.A)
    assert.is_string(initial.B)
    assert.is_true(initial.A ~= initial.B)
    assert.same(initial, ids())
    vim.diagnostic.set(first, buf, a)
    assert.same(initial, ids({ buf = buf }))
    assert.same(initial, ids())
    vim.diagnostic.reset(first, buf)
    assert.same({ B = initial.B }, ids())
  end)
end)
