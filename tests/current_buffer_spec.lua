local api = vim.api
local Trouble = require("trouble")

describe("current buffer diagnostics", function()
  local buf, other, view

  after_each(function()
    if view then
      view:close()
    end
    api.nvim_buf_delete(other, { force = true })
    api.nvim_buf_delete(buf, { force = true })
  end)

  it("includes only the active unnamed buffer even after focusing the panel", function()
    vim.cmd("new")
    buf = api.nvim_get_current_buf()
    other = api.nvim_create_buf(true, false)
    local ns = api.nvim_create_namespace("trouble.current-buffer.test")
    for _, id in ipairs({ buf, other }) do
      vim.diagnostic.set(ns, id, { { lnum = 0, col = 0, message = "diagnostic " .. id } })
    end
    view = Trouble.open({ mode = "diagnostics", filter = { buf = 0 }, focus = true, auto_preview = false })
    assert(vim.wait(1000, function()
      return view:is_open() and api.nvim_get_current_win() == view.win.win
    end))
    local items = Trouble.get_items("diagnostics")
    assert.equals(1, #items)
    assert.equals(buf, items[1].buf)
  end)
end)
