describe("pending references view", function()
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
