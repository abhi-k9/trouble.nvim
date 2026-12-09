local Source = require("trouble.sources.snacks")
local Trouble = require("trouble")
local Actions = require("trouble.config.actions")

describe("jump to a stale result", function()
  local items, target, editor, source_buf, panel, item
  before_each(function()
    editor, source_buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
    target = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(target, 0, -1, false, { "first", "match" })
    item = Source.item({ buf = target, pos = { 2, 0 }, line = "match" })
    items, Source.items = Source.items, { item }
    -- Simulate an edit between picker selection and the eventual jump.
    vim.api.nvim_buf_set_lines(target, 1, -1, false, {})
  end)
  after_each(function()
    if panel then
      panel:close()
    end
    Source.items = items
    vim.api.nvim_buf_delete(target, { force = true })
  end)

  it("keeps the results and editor intact for a failed split-and-close jump", function()
    panel = Trouble.open({ mode = "snacks", auto_jump = false, auto_preview = false, focus = true })
    assert(vim.wait(1000, function()
      return panel:is_open() and vim.api.nvim_get_current_win() == panel.win.win
    end))
    local windows = vim.api.nvim_list_wins()
    Actions.jump_split_close(panel, { item = item })
    assert.same(windows, vim.api.nvim_list_wins())
    assert.equals(panel.win.win, vim.api.nvim_get_current_win())
    assert.equals(source_buf, vim.api.nvim_win_get_buf(editor))
    item.pos = { 1, 0 }
    assert.equals(item, panel:jump(item))
    assert.equals(editor, vim.api.nvim_get_current_win())
    assert.equals(target, vim.api.nvim_win_get_buf(editor))
  end)

  it("opens the list when the only result cannot be auto-jumped to", function()
    panel = Trouble.open({ mode = "snacks", auto_jump = true, auto_preview = false })
    assert(vim.wait(1000, function()
      return panel:is_open()
    end))
    assert.equals(source_buf, vim.api.nvim_win_get_buf(editor))
  end)
end)
