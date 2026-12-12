local View = require("trouble.view")
local Window = require("trouble.view.window")

describe("view cursor lookup", function()
  it("keeps explicit rows usable after the window loses its buffer or closes", function()
    vim.cmd("new")
    local window = Window.new({})
    window.win, window.buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
    -- Echo the requested row to isolate cursor lookup from formatting. An
    -- explicit row only needs the backing buffer to remain valid.
    local view = setmetatable(
      { win = window, renderer = {
        at = function(_, row)
          return { row = row }
        end,
      } },
      View
    )
    assert.same({ row = 1 }, view:at())
    vim.api.nvim_win_set_buf(window.win, vim.api.nvim_create_buf(false, true))
    assert.same({}, view:at())
    window:close()
    assert.same({}, view:at())
    assert.same({ row = 2 }, view:at({ 2, 0 }))
    vim.api.nvim_buf_delete(window.buf, { force = true })
  end)
end)
