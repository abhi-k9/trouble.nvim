describe("references view lifecycle", function()
  local Trouble = require("trouble")
  local Source = require("trouble.sources.lsp")
  local original = Source.get.references
  local source_win, buf, survivor
  local replies
  before_each(function()
    replies = {}
    survivor = vim.api.nvim_get_current_win()
    vim.cmd("new")
    source_win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "old", "new" })
    -- Hold the source callbacks so each test controls the reply order without
    -- depending on a language server or timing a network request.
    Source.get.references = function(reply)
      replies[#replies + 1] = reply
    end
  end)
  after_each(function()
    Source.get.references = original
    for _, entry in ipairs(require("trouble.view").get({ mode = "lsp_references" })) do
      entry.view:close()
    end
    if vim.api.nvim_win_is_valid(source_win) then
      vim.api.nvim_win_close(source_win, true)
    end
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  for _, older_first in ipairs({ true, false }) do
    local order = older_first and "oldest first" or "newest first"
    it("keeps the latest refresh when replies arrive " .. order, function()
      local panel = Trouble.open({ mode = "lsp_references", focus = true, auto_jump = false, auto_refresh = false })
      local function reply(index, row)
        replies[index]({ require("trouble.item").new({ source = "lsp.references", buf = buf, pos = { row, 0 } }) })
      end
      reply(1, 1)
      assert(vim.wait(1000, function()
        return panel:is_open() and vim.api.nvim_get_current_win() == panel.win.win
      end))

      local older, newer = panel:refresh(), panel:refresh()
      if older_first then
        reply(2, 1)
        assert(vim.wait(1000, function()
          return not older:is_pending()
        end))
        assert.is_true(panel.sections[1].fetching)
        reply(3, 2)
      else
        reply(3, 2)
        reply(2, 1)
      end
      assert(vim.wait(1000, function()
        return not older:is_pending() and not newer:is_pending()
      end))
      assert.is_false(panel.sections[1].fetching)
      assert.equals(2, panel:flatten()[1].pos[1])
      local item
      assert(vim.wait(1000, function()
        for row = 1, vim.api.nvim_buf_line_count(panel.win.buf) do
          item = panel:at({ row, 0 }).item
          if item and item.pos[1] == 2 then
            return true
          end
        end
      end))
      panel:jump(item)
      assert.equals(source_win, vim.api.nvim_get_current_win())
      assert.same({ 2, 0 }, vim.api.nvim_win_get_cursor(source_win))
    end)
  end

  it("rejects actions from a cancelled open when the same view is reopened", function()
    local view = Trouble.open({ mode = "lsp_references", focus = false, auto_jump = false, auto_refresh = false })
    local calls = {}
    local function record(_, ctx)
      calls[#calls + 1] = ctx.opts.name
    end
    view:action(record, { name = "old" })
    view:close()
    view:open()
    view:action(record, { name = "new" })
    for index = 2, 1, -1 do
      replies[index]({ require("trouble.item").new({ source = "lsp.references", buf = buf, pos = { index, 0 } }) })
    end
    assert(vim.wait(1000, function()
      return calls[#calls] == "new"
    end))
    assert.same({ "new" }, calls)
    assert.equals(2, view:flatten()[1].pos[1])
  end)

  for _, reason in ipairs({ "explicit close", "source window closure" }) do
    it("ignores an initial reply after " .. reason, function()
      local opts = { mode = "lsp_references", focus = true, auto_jump = false, auto_refresh = false }
      local old = Trouble.toggle(opts)
      assert.is_function(replies[1])
      if reason == "explicit close" then
        Trouble.close(opts)
        old:close()
      else
        vim.api.nvim_win_close(source_win, true)
        vim.cmd("split")
        source_win = vim.api.nvim_get_current_win()
        vim.api.nvim_win_set_buf(source_win, buf)
      end
      local fresh = Trouble.toggle(opts)
      assert.is_function(replies[2])
      local function reply(index)
        replies[index]({ require("trouble.item").new({ source = "lsp.references", buf = buf, pos = { index, 0 } }) })
      end
      reply(2)
      assert(vim.wait(1000, function()
        return fresh:is_open() and vim.api.nvim_get_current_win() == fresh.win.win
      end))
      reply(1)
      assert(vim.wait(1000, function()
        return not old.first_update:is_pending()
      end))
      assert.is_falsy(old:is_open())
      assert.is_truthy(fresh:is_open())
      assert.equals(2, fresh:flatten()[1].pos[1])
      assert.equals(fresh.win.win, vim.api.nvim_get_current_win())
      assert.is_true(vim.api.nvim_win_is_valid(survivor))
    end)
  end
end)
