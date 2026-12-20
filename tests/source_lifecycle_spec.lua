local api = vim.api
local Config = require("trouble.config")
local Item = require("trouble.item")
local Trouble = require("trouble")

describe("picker result ownership", function()
  local tab
  before_each(function()
    vim.cmd.tabnew()
    tab = api.nvim_get_current_tabpage()
  end)
  after_each(function()
    if api.nvim_get_current_tabpage() ~= tab then
      vim.cmd("tabclose!")
    end
    Trouble.close()
    vim.cmd("tabclose!")
  end)

  for _, name in ipairs({ "telescope", "snacks", "fzf" }) do
    it("keeps " .. name .. " results in their original tab after a refresh", function()
      local source = require("trouble.sources." .. name)
      local first = Item.new({ source = name, buf = api.nvim_get_current_buf(), text = "first" })
      source.items = { first }
      local view = Trouble.open({ mode = name, auto_preview = false })
      assert(vim.wait(1000, function()
        return view:is_open()
      end))
      vim.cmd.tabnew()
      local other = Item.new({ source = name, buf = api.nvim_get_current_buf(), text = "second" })
      source.items = { other }
      api.nvim_set_current_tabpage(tab)
      view:refresh()
      assert.equals(first, view.sections[1].items[1])
      vim.cmd("tabclose! #")
    end)
  end

  it("does not deliver a scheduled picker open to another tab or mutate shared options", function()
    local opts = { type = "smart" }
    local called = false
    require("trouble.sources.snacks").open({
      selected = function()
        return {}
      end,
      items = function()
        return { { buf = api.nvim_get_current_buf(), line = "original" } }
      end,
      close = function()
        vim.cmd.tabnew()
      end,
    }, opts)
    vim.schedule(function()
      called = true
    end)
    assert(vim.wait(500, function()
      return called
    end))
    assert.is_false(Trouble.is_open("snacks"))
    assert.equals("smart", opts.type)
  end)

  it("keeps fzf file-only entries and long columns without changing the input", function()
    local fzf = require("trouble.sources.fzf")
    local file = fzf.item({ path = "file.lua", stripped = "file.lua" })
    assert.same({ 1, 0 }, file.pos)
    local row = { path = "file.lua", line = 2, col = 12345, stripped = "file.lua:2:12345:hit" }
    local item = fzf.item(row)
    assert.same({ 2, 12344 }, item.pos)
    assert.equals("hit", item.text)
    assert.is_nil(row.text)
  end)
end)

describe("source discovery", function()
  it("keeps the registered modes and caller options across repeated setup", function()
    local modes = Config.modes()
    local opts = { mode = "diagnostics", modes = { qflist = { focus = true } } }
    Trouble.setup(opts)
    assert.same(modes, Config.modes())
    assert.equals("diagnostics", opts.mode)
    assert.equals("qf.qflist", Config.get("qflist").source)
    assert.is_true(Config.get("qflist").focus)
    Trouble.setup({})
    assert.is_false(Config.get("qflist").focus)
  end)

  it("rescans for late plugins only when the runtime path changes", function()
    local files, rtp, scans = api.nvim_get_runtime_file, vim.o.runtimepath, 0
    Config.modes()
    api.nvim_get_runtime_file = function(pattern, all)
      if pattern == "lua/trouble/sources/*.lua" then
        scans = scans + 1
      end
      return files(pattern, all)
    end
    local ok, err = pcall(function()
      Config.get("diagnostics")
      Config.get("qflist")
      vim.opt.runtimepath:append(vim.fn.tempname())
      Config.get("diagnostics")
      Config.get("diagnostics")
    end)
    api.nvim_get_runtime_file, vim.o.runtimepath = files, rtp
    assert(ok, err)
    assert.equals(1, scans)
  end)
end)

describe("section delivery", function()
  local function section()
    return require("trouble.view.section").new({ source = "diagnostics", groups = {} }, { throttle = {} })
  end

  it("settles immediately when the main window cannot be used", function()
    local current = section()
    current.main = function()
      return nil
    end
    local pending = current:refresh()
    assert(vim.wait(500, function()
      return not pending:is_pending()
    end))
    assert.is_false(current.fetching)
  end)

  it("accepts a single reply even when a provider calls back twice synchronously", function()
    local current = section()
    local item = Item.new({ source = "test", buf = 0 })
    current.finder = function(reply)
      reply({ item })
      reply({})
    end
    current:refresh()
    assert.equals(item, current.items[1])
  end)

  it("releases callbacks after settling a retained promise", function()
    local pending = require("trouble.promise").new(function() end)
    pending:next(function() end)
    pending.resolve()
    assert.equals(0, #pending.queue)
  end)

  it("handles partial coordinates without modifying the provider's position", function()
    local pos = { 0, -1 }
    local item = Item.new({ source = "test", buf = 0, filename = "", pos = pos, end_pos = { [2] = 5 } })
    assert.same({ 0, -1 }, pos)
    assert.same({ 1, 0 }, item.pos)
    assert.same({ 1, 5 }, item.end_pos)
    assert.equals(api.nvim_get_current_buf(), item.buf)
  end)
end)
