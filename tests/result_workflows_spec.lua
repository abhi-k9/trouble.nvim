local Sort = require("trouble.sort")
local Spec = require("trouble.spec")
local Trouble = require("trouble")

describe("result ordering", function()
  it("compares coordinates in order and keeps equal and missing keys stable", function()
    local a = { pos = { 1, 0 }, end_pos = { 20, 0 } }
    local b = { pos = { 2, 0 }, end_pos = { 2, 0 } }
    local c = { pos = { 2, 0 }, end_pos = { 2, 0 } }
    local items = { c, b, a }
    assert.same({ a, c, b }, Sort.sort(items, Spec.sort({ "severity", "pos" }), { opts = {} }))
    b.severity = 1
    assert.same({ b, c, a }, Sort.sort(items, Spec.sort("-severity"), { opts = {} }))
  end)
end)

describe("workspace diagnostics", function()
  it("requests on open and manual refresh and listens for published diagnostics", function()
    local original = vim.lsp.buf.workspace_diagnostics
    local pulls = 0
    vim.lsp.buf.workspace_diagnostics = function()
      pulls = pulls + 1
    end
    local view
    local buf = vim.api.nvim_create_buf(false, true)
    local ok, err = pcall(function()
      view = Trouble.open({ mode = "workspace_diagnostics", auto_preview = false })
      assert(vim.wait(1000, function()
        return view:is_open()
      end))
      vim.diagnostic.set(vim.api.nvim_create_namespace("trouble.workspace.test"), buf, {
        { lnum = 0, col = 0, message = "workspace diagnostic" },
      })
      assert(vim.wait(1000, function()
        return #Trouble.get_items("workspace_diagnostics") == 1
      end))
      assert.equals(1, pulls)
      Trouble.refresh("workspace_diagnostics")
      assert.equals(2, pulls)
      vim.api.nvim_buf_delete(buf, { force = true })
      Trouble.refresh("workspace_diagnostics")
      assert.equals(0, #Trouble.get_items("workspace_diagnostics"))
    end)
    vim.lsp.buf.workspace_diagnostics = original
    if view then
      view:close()
    end
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_delete(buf, { force = true })
    end
    assert(ok, err)
  end)
end)

describe("resuming a quickfix list", function()
  it("jumps to the pattern and restores the original results after the list changes", function()
    local buf = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "first", "second", "target" })
    vim.fn.setqflist({}, " ", { items = { { bufnr = buf, pattern = "^target$", text = "match" } } })
    local view = Trouble.open({ mode = "qflist", follow = false, auto_preview = false, focus = true })
    assert(vim.wait(1000, function()
      return view:is_open() and vim.api.nvim_get_current_win() == view.win.win
    end))
    local row = vim.api.nvim_buf_line_count(view.win.buf)
    vim.api.nvim_win_set_cursor(view.win.win, { row, 0 })
    view:action("jump_hide")
    assert(vim.wait(1000, function()
      return not view:is_open()
    end))
    assert.same({ 3, 0 }, vim.api.nvim_win_get_cursor(0))
    vim.fn.setqflist({}, "r", { items = {} })
    vim.cmd("tabnew")
    assert.is_nil(Trouble.resume())
    vim.cmd("tabclose")
    vim.cmd("Trouble resume")
    assert.is_truthy(view:is_open())
    assert.equals(1, #Trouble.get_items("qflist"))
    assert.equals(row, vim.api.nvim_win_get_cursor(view.win.win)[1])
    view:close()
    vim.api.nvim_buf_delete(buf, { force = true })
  end)
end)

describe("LSP location cache", function()
  it("distinguishes reference options and executes each command", function()
    local lsp = require("trouble.sources.lsp")
    local original, requests = lsp.request, {}
    require("trouble.cache").locations:clear()
    lsp.request = function(method, params)
      local p = params({ offset_encoding = "utf-16" })
      requests[#requests + 1] = p.context and p.context.includeDeclaration or p.command or false
      return require("trouble.promise").resolve({})
    end
    local ok, err = pcall(function()
      local function query(source, params)
        local done = false
        source(function()
          done = true
        end, { opts = { params = params } })
        assert(vim.wait(500, function()
          return done
        end))
      end
      query(lsp.get.references, { include_declaration = true })
      query(lsp.get.references, { include_declaration = false })
      query(lsp.get.references, { include_declaration = true })
      query(lsp.get.command, { command = "again" })
      query(lsp.get.command, { command = "again" })
      assert.same({ true, false, "again", "again" }, requests)
    end)
    lsp.request = original
    require("trouble.cache").locations:clear()
    assert(ok, err)
  end)
end)

describe("section refresh deadline", function()
  it("ignores replies after timeout or close", function()
    local section = require("trouble.view.section").new({ source = "diagnostics", groups = {} }, { throttle = {} })
    local reply
    section.finder = function(cb)
      reply = cb
    end
    local delayed = section:refresh()
    assert(vim.wait(3000, function()
      return not delayed:is_pending()
    end))
    local item = require("trouble.item").new({ source = "test", buf = vim.api.nvim_get_current_buf() })
    reply({ item })
    assert.equals(0, #section.items)
    local stopped = section:refresh()
    section:stop()
    reply({ item })
    assert(vim.wait(500, function()
      return not stopped:is_pending()
    end))
    assert.equals(0, #section.items)
  end)
end)

describe("workspace diagnostic ordering", function()
  it("matches a full sort across updates and preserves all items beyond the display cap", function()
    local ns = vim.api.nvim_create_namespace("trouble.test.workspace.order")
    local buffers = {}
    local source = require("trouble.sources.diagnostics")
    source.setup()
    for i = 1, 3 do
      local buf = vim.api.nvim_create_buf(false, true)
      buffers[i] = buf
      local diagnostics = {}
      for j = 1, 90 do
        diagnostics[j] = { lnum = j % 10, col = 0, message = tostring(j), severity = j % 4 + 1 }
      end
      vim.diagnostic.set(ns, buf, diagnostics)
    end
    local sort = Spec.sort({ "severity", "filename", "pos", "message" })
    -- The ordinary sort is the reference for the cached workspace order.
    -- Compare every item, including those beyond the default display limit.
    local function verify(count)
      local expected
      source.get(function(items)
        expected = Sort.sort(items, sort, { opts = {} })
      end, { opts = {} })
      source.get(function(items, sorted)
        assert.is_true(sorted)
        assert.equals(count, #items)
        for i, item in ipairs(items) do
          assert.equals(expected[i], item)
        end
      end, { opts = {}, sort = sort })
    end
    verify(270)
    vim.diagnostic.reset(ns, buffers[1])
    verify(180)
    for _, buf in ipairs(buffers) do
      vim.api.nvim_buf_delete(buf, { force = true })
    end
  end)
end)
