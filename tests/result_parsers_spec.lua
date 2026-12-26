local api = vim.api
local TS = require("trouble.view.treesitter")
local Text = require("trouble.view.text")

describe("optional result highlighting", function()
  local buf, notify, warnings, add
  before_each(function()
    buf = api.nvim_create_buf(false, true)
    warnings = {}
    add = vim.treesitter.language.add
    notify = vim.notify_once
    vim.notify_once = function(msg)
      table.insert(warnings, msg)
    end
  end)

  after_each(function()
    vim.notify_once = notify
    vim.treesitter.language.add = add
    api.nvim_buf_delete(buf, { force = true })
    assert.is_nil(TS.cache[buf])
  end)

  it("highlights available languages without warning about plain results", function()
    local text = Text.new()
    text:nl():append("plain text", "ts.trouble_test_missing")
    text:nl():append("local value = 1", "ts.lua")
    text:render(buf)
    assert(vim.wait(1000, function()
      return TS.cache[buf] and TS.cache[buf].lua ~= nil
    end))
    assert.same({ "plain text", "local value = 1" }, api.nvim_buf_get_lines(buf, 0, -1, false))
    assert.is_true(TS.cache[buf].lua.enabled)
    assert.is_nil(TS.cache[buf].trouble_test_missing)
    assert.same({}, warnings)
  end)

  it("retries a missing parser on the next render", function()
    local regions = { lua = { { { 0, 0, 0, 1 } } } }
    api.nvim_buf_set_lines(buf, 0, -1, false, { "x" })
    vim.treesitter.language.add = function()
      return nil, "not installed"
    end
    TS.attach(buf, regions)
    assert.is_nil(TS.cache[buf].lua)
    assert.same({}, warnings)

    vim.treesitter.language.add = add
    TS.attach(buf, regions)
    assert.is_true(TS.cache[buf].lua.enabled)
  end)

  it("still reports unexpected loader errors", function()
    vim.treesitter.language.add = function()
      error("broken grammar")
    end
    TS.attach(buf, { lua = {} })
    assert.is_nil(TS.cache[buf].lua)
    assert.matches("broken grammar", warnings[1])
  end)
end)
