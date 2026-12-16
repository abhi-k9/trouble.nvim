local api = vim.api
local Filter = require("trouble.filter")
local Item = require("trouble.item")
local Main = require("trouble.view.main")
local Preview = require("trouble.view.preview")
local Qf = require("trouble.sources.qf")
local Snacks = require("trouble.sources.snacks")
local Telescope = require("trouble.sources.telescope")
local Trouble = require("trouble")
local windows = vim.fn.has("win32") == 1

describe("literal result paths", function()
  local root, literal, expanded, tag, view, buffers
  local function write(name, text)
    vim.fn.mkdir(vim.fs.dirname(name), "p")
    assert.equals(0, vim.fn.writefile({ "first", text }, name))
    return name
  end

  before_each(function()
    tag = vim.env.FORK_TAG
    vim.env.FORK_TAG = "expanded"
    buffers = {}
    for _, b in ipairs(api.nvim_list_bufs()) do
      buffers[b] = true
    end
    vim.cmd("tabnew")
    root = vim.fn.tempname()
    vim.fn.mkdir(root, "p")
    root = assert(vim.uv.fs_realpath(root))
    root = vim.fs.normalize(root)
    literal = write(root .. "/$FORK_TAG/marker.txt", "literal")
    expanded = write(root .. "/expanded/marker.txt", "expanded")
  end)

  after_each(function()
    if view then
      view:close()
    end
    view = nil
    vim.cmd("tabclose!")
    vim.fn.setqflist({}, "f")
    for _, b in ipairs(api.nvim_list_bufs()) do
      if not buffers[b] and api.nvim_buf_is_valid(b) then
        api.nvim_buf_delete(b, { force = true })
      end
    end
    vim.env.FORK_TAG = tag
    vim.fn.delete(root, "rf")
  end)

  local function line(buf)
    return api.nvim_buf_get_lines(buf, 1, 2, false)[1]
  end

  local function panel()
    view = Trouble.open({ mode = "qflist", focus = true, auto_refresh = false, auto_preview = false, follow = false })
    assert(vim.wait(1500, function()
      return view:is_open() and api.nvim_get_current_win() == view.win.win
    end))
    api.nvim_win_set_cursor(view.win.win, { api.nvim_buf_line_count(view.win.buf), 0 })
    return view
  end

  local function list(buf)
    local entries = { { bufnr = buf, lnum = 2, col = 2, text = "match" } }
    vim.fn.setqflist(entries)
    vim.fn.setloclist(0, entries)
  end

  it("keeps quickfix and location list names, groups and current-buffer filters distinct", function()
    local buf = vim.fn.bufadd(literal)
    local alt = vim.fn.bufadd(expanded)
    api.nvim_win_set_buf(0, buf)
    list(buf)
    assert.equals(literal, Qf.get_list({ win = api.nvim_get_current_win() })[1].filename)
    vim.fn.setqflist({ { bufnr = buf, lnum = 2, text = "same" }, { bufnr = alt, lnum = 2, text = "same" } }, "r")
    local entries = Qf.get_list()
    assert.is_not_equal(entries[1].id, entries[2].id)
    local ctx = { main = Main.get(), opts = {} }
    assert.equals(literal, ctx.main.filename)
    assert.is_true(Filter.is(entries[1], { buf = 0 }, ctx))
    assert.is_false(Filter.is(entries[2], { buf = 0 }, ctx))
    local win = panel().win
    local text = table.concat(api.nvim_buf_get_lines(win.buf, 0, -1, false), "\n")
    assert(text:find("$FORK_TAG", 1, true) and text:find("expanded", 1, true), text)
  end)

  it("reopens the original quickfix file after wiping its buffer and changing cwd", function()
    local buf = vim.fn.bufadd(literal)
    list(buf)
    panel()
    local item = view:at().item
    api.nvim_buf_delete(buf, { force = true })
    vim.cmd.tcd(root .. "/expanded")
    api.nvim_feedkeys(vim.keycode("<CR>"), "xt", false)
    assert(vim.wait(1000, function()
      return api.nvim_get_current_win() ~= view.win.win
    end))
    assert.equals("literal", line(0))
    assert.same({ 2, 1 }, api.nvim_win_get_cursor(0))
    assert.equals(api.nvim_get_current_buf(), item.buf)
  end)

  it("keeps the picker cwd, literal spelling and both kinds of preview", function()
    local path = write(root .. "/$FORK_TAG/é # % [a].txt", "special")
    local result = { cwd = root, filename = "$FORK_TAG/é # % [a].txt", lnum = 2, col = 3 }
    local item = Telescope.item(result)
    assert.equals(path, Snacks.item({ cwd = root, file = result.filename }).filename)
    assert.equals(path, Telescope.item({ cwd = root, filename = path }).filename)
    assert.equals(path, item.filename)
    vim.cmd.tcd(root .. "/expanded")
    local scratch = assert(Preview.create(item, { scratch = true }))
    assert.equals("special", line(scratch))
    assert.equals("", api.nvim_buf_get_name(scratch))
    local normal = assert(Preview.create(item))
    api.nvim_buf_set_lines(normal, 1, 2, false, { "unsaved" })
    local other = Telescope.item({ path = path, lnum = 2 })
    assert.equals(normal, Preview.create(other, { scratch = true }))
    Item.add_text({ other }, { mode = "full" })
    assert.equals("unsaved", other.text)
    assert.equals("unsaved", line(normal))
  end)

  it("places both preview cursors on the match and leaves focus in the list", function()
    local buf = vim.fn.bufadd(literal)
    list(buf)
    panel()
    local item = view:at().item
    for _, scratch in ipairs({ true, false }) do
      Preview.open(view, item, { scratch = scratch })
      local preview = assert(Preview.preview)
      assert.equals(view.win.win, api.nvim_get_current_win())
      assert.equals("literal", line(preview.buf))
      assert.same({ 2, 1 }, api.nvim_win_get_cursor(preview.win))
      assert.equals(not scratch, preview.buf == buf)
      Preview.close(view)
    end
  end)

  it("never treats brackets as a matching buffer pattern", function()
    local wrong = vim.fn.bufadd(write(root .. "/a.txt", "wrong"))
    vim.fn.bufload(wrong)
    local item = Telescope.item({ path = write(root .. "/[ab].txt", "brackets") })
    assert.equals("brackets", line(assert(Preview.create(item, { scratch = true }))))
  end)

  it("preserves the picker root for relative paths even without a supplied cwd", function()
    vim.cmd.tcd(root .. "/expanded")
    local item = Snacks.item({ file = "marker.txt" })
    write(root .. "/elsewhere/marker.txt", "elsewhere")
    vim.cmd.tcd(root .. "/elsewhere")
    assert.equals("expanded", line(assert(Preview.create(item, { scratch = true }))))
  end)

  if not windows then
    it("traverses a symlink before its parent and preserves ordinary aliases and missing leaves", function()
      write(root .. "/src/marker.txt", "lexical")
      write(root .. "/other/src/marker.txt", "physical")
      vim.fn.mkdir(root .. "/other/build", "p")
      assert(vim.uv.fs_symlink(root .. "/other/build", root .. "/alias"))
      local prefix = root .. "/alias/../src/"
      local item = Telescope.item({ path = prefix .. "marker.txt", lnum = 2, col = 2 })
      list(vim.fn.bufadd(expanded))
      panel():jump(item, { vsplit = true })
      assert.equals("physical", line(0))
      assert.same({ 2, 1 }, api.nvim_win_get_cursor(0))
      assert.equals(root .. "/alias/new", Telescope.item({ path = root .. "/alias/new" }).filename)
      local missing = Telescope.item({ path = prefix .. "missing" })
      assert.equals(root .. "/other/src/missing", missing.filename)
      assert.is_truthy(view:jump(missing, { split = true }))
      assert.equals(missing.filename, api.nvim_buf_get_name(0))
    end)

    it("treats a POSIX backslash as a filename character", function()
      local path = write(root .. "/back\\slash.txt", "backslash")
      assert.equals("backslash", line(Preview.create(Telescope.item({ path = path }))))
    end)
  end

  it("decodes file URIs once and leaves non-file schemes opaque", function()
    local path = write(root .. "/$FORK_TAG/100%23 #.txt", "encoded")
    local uri = (vim.uri and vim.uri.from_fname or vim.uri_from_fname)(path)
    local item = Telescope.item({ path = uri })
    assert.equals(path, item.filename)
    assert.equals("encoded", line(Preview.create(item)))
    -- Check UNC spelling without connecting to a remote share.
    assert.equals("//server/share/file", Telescope.item({ path = "file://server/share/file" }).filename)
    local virtual = "jdt://pkg/$FORK_TAG/a/../b%23?x#y"
    local vbuf = vim.fn.bufadd(virtual)
    api.nvim_buf_set_lines(vbuf, 0, -1, false, { "virtual" })
    local target = Snacks.item({ cwd = root, file = virtual })
    assert.equals(virtual, target.filename)
    assert.equals(vbuf, Preview.create(target, { scratch = true }))
  end)

  it("does not navigate or split for stale unnamed results or out-of-range locations", function()
    local buf = api.nvim_create_buf(true, false)
    list(buf)
    panel()
    local item = view:at().item
    api.nvim_buf_delete(buf, { force = true })
    local layout = vim.fn.winlayout()
    assert.is_nil(Preview.create(item, { scratch = true }))
    for _, target in ipairs({ item, Telescope.item({ path = literal, lnum = 4 }) }) do
      assert.is_nil(view:jump(target, { split = true }))
      assert.equals(view.win.win, api.nvim_get_current_win())
      assert.same(layout, vim.fn.winlayout())
    end
  end)
  it("uses the original grep entry before Telescope computes a lexical path", function()
    local entry = setmetatable({ cwd = root, filename = "$FORK_TAG/marker.txt" }, {
      __index = function(_, key)
        if key == "path" then
          error("computed path would discard source spelling")
        end
      end,
    })
    assert.equals(literal, Telescope.item(entry).filename)
  end)

  it("uses the live buffer after a rename and refreshes a pinned main window", function()
    local buf = vim.fn.bufadd(literal)
    api.nvim_win_set_buf(0, buf)
    local pinned = Main.get()
    list(buf)
    local item = Qf.get_list()[1]
    api.nvim_buf_set_lines(buf, 1, 2, false, { "changed" })
    local renamed = root .. "/$FORK_TAG/new.txt"
    api.nvim_buf_set_name(buf, renamed)
    assert.equals(renamed, Main.get(pinned).filename)
    assert.equals(buf, Preview.create(item, { scratch = true }))
    panel():jump(item)
    assert.equals(buf, api.nvim_get_current_buf())
    assert.equals("changed", api.nvim_get_current_line())
    assert.is_true(vim.bo.modified)
  end)

  it("keeps LSP symbols and other-file references on the same line distinct", function()
    local Lsp = require("trouble.sources.lsp")
    local uri = vim.uri and vim.uri.from_fname or vim.uri_from_fname
    local client = { id = 10, name = "fixture", offset_encoding = "utf-16" }
    local range = { start = { line = 1, character = 2 }, ["end"] = { line = 1, character = 3 } }
    local buf = vim.fn.bufadd(literal)
    api.nvim_win_set_buf(0, buf)
    api.nvim_buf_set_lines(buf, 1, 2, false, { "🙂modified" })
    api.nvim_win_set_cursor(0, { 2, 0 })
    local locations = {
      { uri = uri(literal), range = range },
      { uri = uri(expanded), range = range },
    }
    local items = Lsp.get_items(client, locations)
    assert.equals(1, #items)
    assert.equals(expanded, items[1].filename)
    assert.equals("expanded", items[1].text)
    local symbols = Lsp.results_to_items(client, {
      { name = "result", kind = 12, range = range, selectionRange = range },
    }, uri(literal))
    assert.equals(literal, symbols[1].filename)
    assert.equals(buf, symbols[1].buf)
    assert.equals("modified", symbols[1].text)
    assert.same({ 2, 4 }, symbols[1].pos)
  end)

  it("refuses a directory or a rejected switch without losing the panel", function()
    list(vim.fn.bufadd(literal))
    panel()
    local layout = vim.fn.winlayout()
    assert.is_nil(view:jump(Telescope.item({ path = root }), { vsplit = true }))
    local main = view:main().win
    vim.wo[main].winfixbuf = true
    assert.is_nil(view:jump(Telescope.item({ path = literal })))
    assert.equals(view.win.win, api.nvim_get_current_win())
    assert.same(layout, vim.fn.winlayout())
  end)

  it("does not query the filesystem for ordinary or hidden picker paths", function()
    local realpath, stat, lstat = vim.uv.fs_realpath, vim.uv.fs_stat, vim.uv.fs_lstat
    local function unexpected()
      error("filesystem query during conversion")
    end
    vim.uv.fs_realpath, vim.uv.fs_stat, vim.uv.fs_lstat = unexpected, unexpected, unexpected
    local ok, err = pcall(function()
      for i = 1, 1000 do
        local filename = root .. "/.hidden/$FORK_TAG/file" .. i .. ".txt"
        assert(Telescope.item({ path = filename }).filename == filename)
      end
    end)
    vim.uv.fs_realpath, vim.uv.fs_stat, vim.uv.fs_lstat = realpath, stat, lstat
    assert(ok, err)
  end)
end)
