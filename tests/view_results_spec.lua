local api = vim.api
local Preview = require("trouble.view.preview")
local Trouble = require("trouble")

describe("result panels", function()
  local buf, tab, views

  before_each(function()
    vim.cmd("tabnew")
    tab, buf, views = api.nvim_get_current_tabpage(), api.nvim_get_current_buf(), {}
    api.nvim_buf_set_name(buf, vim.fn.tempname() .. ".lua")
    api.nvim_buf_set_lines(buf, 0, -1, false, { "one", "two", "three" })
    local items = {}
    for i = 1, 3 do
      items[i] = { bufnr = buf, lnum = i, col = 1, text = "match " .. i }
    end
    vim.fn.setqflist({}, " ", { items = items })
    vim.fn.setloclist(0, {}, " ", { items = items })
  end)

  after_each(function()
    for _, view in ipairs(views) do
      view:close()
    end
    Preview.close()
    if api.nvim_get_current_tabpage() ~= tab then
      vim.cmd("tabclose!")
    end
    vim.cmd("tabclose!")
    if api.nvim_buf_is_valid(buf) then
      api.nvim_buf_delete(buf, { force = true })
    end
  end)

  local function open(opts)
    local view = Trouble.open(vim.tbl_extend("force", {
      mode = "qflist",
      auto_refresh = false,
      auto_preview = false,
      follow = false,
      focus = true,
      restore = false,
    }, opts or {}))
    views[#views + 1] = view
    assert(vim.wait(1000, function()
      return view:is_open() and api.nvim_get_current_win() == view.win.win
    end))
    return view
  end

  it("drops queued actions when the tab changes or the same panel is resumed", function()
    local view = open()
    local calls = {}
    local function record(_, ctx)
      calls[#calls + 1] = ctx.opts.name
    end
    view:action(record, { name = "other tab" })
    vim.cmd("tabnew")
    local drained = false
    vim.schedule(function()
      drained = true
    end)
    assert(vim.wait(500, function()
      return drained
    end))
    vim.cmd("tabclose!")
    view:action(record, { name = "old window" })
    view:close()
    assert.equals(view, Trouble.resume())
    view:action(record, { name = "current window" })
    assert(vim.wait(500, function()
      return calls[#calls] == "current window"
    end))
    assert.same({ "current window" }, calls)
  end)

  it("counts and returns only surviving results after deleting a nested row", function()
    local view = open({ title = "All {count}" })
    assert.equals(3, view:count()) -- Populate all ancestor caches.
    view:delete(view:at({ 3, 0 }).node)
    assert.equals(2, view:count())
    assert.equals(2, #view:flatten())
    assert.equals(2, #Trouble.get_items("qflist"))
    assert.equals(3, #vim.fn.getqflist())
    assert(vim.wait(500, function()
      return api.nvim_buf_get_lines(view.win.buf, 0, 1, false)[1]:find("All%s+2") ~= nil
    end))
    view:delete(view:at({ 2, 0 }).node)
    assert.equals(0, #Trouble.get_items("qflist"))
    Trouble.refresh("qflist")
    assert.equals(3, #Trouble.get_items("qflist"))
  end)

  it("keeps a separate display limit per section and refills deleted slots", function()
    local view = open({ sections = { "qflist", "loclist" }, max_items = 1 })
    assert.equals(2, view:count())
    assert.equals(6, #Trouble.get_items("qflist"))
    view:delete(view:at({ 2, 0 }).node)
    assert.equals(2, view:count())
    assert.equals(5, #Trouble.get_items("qflist"))
    assert.equals(2, view.sections[1].items[1].pos[1])
    assert.equals(1, view.sections[2].items[1].pos[1])
  end)

  it("does not auto-jump when a limit of one hides other results", function()
    local view = open({ max_items = 1, auto_jump = true })
    assert.equals(1, view:count())
    assert.equals(3, #Trouble.get_items("qflist"))
  end)

  it("isolates open, toggle and close by tab", function()
    local first = open()
    vim.cmd("tabnew")
    assert.is_false(Trouble.is_open("qflist"))
    local second = Trouble.toggle({ mode = "qflist", auto_preview = false })
    assert.is_truthy(second)
    views[#views + 1] = second
    assert(vim.wait(500, function()
      return second:is_open()
    end))
    Trouble.close("qflist")
    assert.is_truthy(first:is_open())
    assert.is_false(Trouble.is_open("qflist"))
    vim.cmd("tabclose!")
    assert.is_true(Trouble.is_open("qflist"))
  end)

  it("initializes an automatic panel only once if setup overlaps a tab switch", function()
    -- Use a fresh process so the test can control the very first setup tick.
    local child = vim
      .system({ vim.v.progpath, "--clean", "-l", "-" }, {
        text = true,
        stdin = [[
        vim.opt.runtimepath:prepend(vim.fn.getcwd())
        vim.fn.setqflist({ { bufnr = vim.api.nvim_get_current_buf(), lnum = 1, text = "match" } })
        require("trouble").setup({ modes = { qflist = { auto_open = true } } })
        vim.cmd("tabnew")
        for _ = 1, 2 do
          assert(vim.wait(500, function()
            return require("trouble").is_open("qflist")
          end))
          assert(#require("trouble.view").get({ mode = "qflist" }) == 1)
          vim.cmd("tabprevious")
        end
      ]],
      })
      :wait(3000)
    assert(child.code == 0, child.stderr)
  end)

  it("defers a background refresh until its own editor tab is active", function()
    local view = open({ auto_refresh = true })
    vim.cmd("tabnew")
    vim.fn.setqflist({}, "r", { items = { { bufnr = buf, lnum = 2, text = "updated" } } })
    api.nvim_exec_autocmds("QuickFixCmdPost", { pattern = "vimgrep" })
    assert.is_true(view.sections[1].dirty)
    assert.equals(3, view:count())
    api.nvim_set_current_tabpage(tab)
    assert(vim.wait(500, function()
      return view:count() == 1
    end))
    assert.equals("updated", view:flatten()[1].text)
    vim.cmd("tabclose! #")
  end)

  for _, action in ipairs({ "close", "toggle_preview", "leave" }) do
    it("discards a delayed preview on " .. action, function()
      local view = open({ auto_preview = true, throttle = { preview = { ms = 40, debounce = true } } })
      api.nvim_win_set_cursor(view.win.win, { 2, 0 })
      api.nvim_exec_autocmds("CursorMoved", { buffer = view.win.buf })
      if action == "leave" then
        view:goto_main()
      else
        view:action(action)
      end
      vim.wait(120)
      assert.is_false(Preview.is_open())
    end)
  end

  it("can preview again after cancelling a pending call", function()
    local view = open({ auto_preview = true })
    api.nvim_win_set_cursor(view.win.win, { 2, 0 })
    api.nvim_exec_autocmds("CursorMoved", { buffer = view.win.buf })
    view:close_preview()
    api.nvim_win_set_cursor(view.win.win, { 3, 0 })
    api.nvim_exec_autocmds("CursorMoved", { buffer = view.win.buf })
    assert(vim.wait(500, function()
      return Preview.item() == view:at().item
    end))
    assert.equals(2, Preview.item().pos[1])
  end)

  it("allocates no scratch buffers for missing files", function()
    local item = require("trouble.item").new({ filename = vim.fn.tempname(), source = "qf" })
    local count = #api.nvim_list_bufs()
    for _ = 1, 5 do
      assert.is_nil(Preview.create(item, { scratch = true }))
    end
    assert.equals(count, #api.nvim_list_bufs())
  end)

  it("renders a shared diagnostic independently in single-line and multiline views", function()
    local ns = api.nvim_create_namespace("trouble.tests.render")
    vim.diagnostic.set(ns, buf, { { lnum = 0, col = 0, message = "one\ntwo" } })
    local function render(multiline)
      local view = open({
        mode = "diagnostics",
        filter = { buf = buf },
        groups = {},
        format = "{message}",
        multiline = multiline,
        new = true,
      })
      local lines = api.nvim_buf_get_lines(view.win.buf, 0, -1, false)
      view:close()
      return vim.tbl_map(vim.trim, lines)
    end
    assert.same({ "one two" }, render(false))
    assert.same({ "one", "two" }, render(true))
  end)

  it("limits highlight overrides to the specified field", function()
    local format = require("trouble.format").format
    local ctx = { item = { source = "diagnostics", severity = 1 }, opts = {} }
    local fields = format("{severity:Title}{severity}", ctx)
    assert.equals("Title", fields[1].hl)
    assert.equals("DiagnosticError", fields[2].hl)
  end)
end)
