local child = require("mini.test").new_child_neovim()

describe("counted actions", function()
  before_each(function()
    child.start()
    child.api.nvim_ui_attach(100, 30, { rgb = true })
    child.lua([[
      vim.opt.rtp:prepend(vim.uv.cwd())
      trouble = require("trouble")
      trouble.setup({ auto_preview = false, auto_refresh = false, follow = false, restore = false })
      local buf = vim.api.nvim_get_current_buf()
      vim.api.nvim_buf_set_name(buf, vim.fn.tempname() .. ".txt")
      local lines, entries, diagnostics = {}, {}, {}
      for i = 1, 6 do
        lines[i] = "line " .. i
        entries[i] = { bufnr = buf, lnum = i, text = lines[i] }
        diagnostics[i] = { lnum = i - 1, col = 0, message = lines[i] }
      end
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
      vim.fn.setqflist(entries)
      vim.fn.setloclist(0, entries)
      vim.diagnostic.set(vim.api.nvim_create_namespace("counts"), buf, diagnostics)
      function position()
        local item = view:at().item
        return item and item.pos[1]
      end
    ]])
  end)

  after_each(function()
    child.stop()
  end)

  local function wait_for(expr)
    assert(
      vim.wait(2000, function()
        return child.lua_get(expr)
      end, 10),
      expr
    )
  end

  local function open(mode, opts)
    child.lua(
      [[
      local mode, opts = ...
      view = trouble.open(vim.tbl_extend("force", { mode = mode, focus = true }, opts))
    ]],
      { mode, opts or {} }
    )
    wait_for("view:is_open() and vim.api.nvim_get_current_win() == view.win.win")
  end

  for _, mode in ipairs({ "qflist", "loclist", "diagnostics" }) do
    it("counts results in " .. mode .. " through panel mappings and Lua actions", function()
      open(mode, { keys = { ["<F5>"] = "first", ["<F6>"] = "last" } })
      for _, case in ipairs({ { "<F5>", 1 }, { "3]]", 4 }, { "2[[", 2 }, { "2<F6>", 5 }, { "3<F5>", 3 } }) do
        child.type_keys(case[1])
        wait_for("position() == " .. case[2])
      end
      child.lua("trouble.next({ jump = true })")
      wait_for([[position() == 4 and vim.fn.line(".") == 4]])
    end)
  end

  it("leaves empty, single and out-of-range results in place", function()
    open("qflist")
    child.lua([[
      view:move({ idx = 4 })
      function checkpoint()
        view:action(function(_, ctx) checked = ctx.count1 end)
      end
      vim.keymap.set("n", "Q", checkpoint, { buffer = view.win.buf })
    ]])
    child.type_keys("3]]4[[7Q")
    wait_for("checked == 7")
    assert.equals(4, child.lua_get("position()"))
    child.lua([[
      view:close()
      vim.fn.setqflist({ vim.fn.getqflist()[1] })
    ]])
    open("qflist")
    child.lua([[
      view:move({ idx = 1 })
      view:action("next", { jump = true })
      checkpoint()
    ]])
    wait_for("checked == 1")
    assert.equals(1, child.lua_get("position()"))
    assert.is_true(child.lua_get("vim.api.nvim_get_current_win() == view.win.win"))
    child.lua([[view:close(); vim.fn.setqflist({}); checked = nil]])
    open("qflist", { open_no_results = true })
    child.lua([[view:action("next"); checkpoint()]])
    wait_for("checked == 1")
    assert.is_true(child.lua_get("position() == nil"))
  end)

  it("counts visible file headings only with opt-in mappings", function()
    child.lua([[
      local entries = {}
      for i = 1, 3 do
        local buf = vim.fn.bufadd(vim.fn.tempname() .. ".txt")
        for line = 1, 2 do
          entries[#entries + 1] = { bufnr = buf, lnum = line, text = "match" }
        end
      end
      vim.fn.setqflist(entries)
    ]])
    open("qflist", { keys = { ["<F7>"] = "next_file", ["<F8>"] = "prev_file" } })
    child.type_keys("2<F7>")
    wait_for([[vim.fn.line(".") == 7]])
    child.type_keys("j<F8>")
    wait_for([[vim.fn.line(".") == 4]])
    child.type_keys("zM")
    wait_for([[vim.fn.line("$") == 3]])
    child.type_keys("gg<F7>")
    wait_for([[vim.fn.line(".") == 2]])
  end)

  it("applies counted fold changes to a nested list", function()
    open("qflist", { groups = { "filename", "source" } })
    child.type_keys("zM")
    wait_for("view.renderer.foldlevel == 0")
    child.type_keys("2zr")
    wait_for("view.renderer.foldlevel == 2")
    child.type_keys("2zm")
    wait_for("view.renderer.foldlevel == 0")
  end)

  it("queues independent counts while waiting for the first source reply", function()
    child.lua([[
      local qf = require("trouble.sources.qf")
      qf.get.qflist = function(cb) reply = cb end
      local options = { jump = false, tag = "custom" }
      calls = {}
      vim.keymap.set("n", "Q", function()
        view = trouble.first("qflist")
        view:action(function(_, ctx)
          calls[#calls + 1] = { ctx.count1, ctx.item.pos[1], ctx.opts == options, ctx.opts.tag }
        end, options)
      end)
    ]])
    child.type_keys("3Q2Q")
    wait_for("reply ~= nil")
    assert.same({}, child.lua_get("calls"))
    child.lua([[reply(require("trouble.sources.qf").get_list())]])
    wait_for("#calls == 2")
    assert.same({ { 3, 3, true, "custom" }, { 2, 2, true, "custom" } }, child.lua_get("calls"))
  end)
end)
