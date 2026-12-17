local api = vim.api
local Preview = require("trouble.view.preview")
local Trouble = require("trouble")

-- Read the actual range highlighted by the preview, including its exclusive
-- end byte. A cursor alone cannot tell whether the end of a range is right.
local function preview_text(view, item, expected)
  view:preview(item)
  local preview = assert(Preview.preview)
  assert.equals(view.win.win, api.nvim_get_current_win())
  assert.same(expected, api.nvim_win_get_cursor(preview.win))
  local marks = api.nvim_buf_get_extmarks(preview.buf, require("trouble.view.render").ns, 0, -1, { details = true })
  for _, mark in ipairs(marks) do
    local d = mark[4]
    if d.hl_group == "TroublePreview" then
      return api.nvim_buf_get_text(preview.buf, mark[2], mark[3], d.end_row, d.end_col, {})
    end
  end
  error("missing preview range")
end

describe("quickfix and location list columns", function()
  local win, buf, tab, view, path, other

  before_each(function()
    vim.cmd("tabnew")
    tab, win, buf = api.nvim_get_current_tabpage(), api.nvim_get_current_win(), api.nvim_get_current_buf()
    path = vim.fn.tempname() .. " %.lua"
    api.nvim_buf_set_name(buf, path)
    api.nvim_buf_set_lines(buf, 0, -1, false, { "\tTARGETabcdefghij", "你é🙂éZ", "   indent", "a\tb\tend" })
    vim.bo[buf].tabstop = 8
  end)

  after_each(function()
    if view then
      view:close()
    end
    view = nil
    Preview.close()
    if api.nvim_get_current_tabpage() ~= tab then
      vim.cmd("tabclose!")
    end
    vim.cmd("tabclose!")
    vim.fn.setqflist({}, "f")
    for _, id in ipairs({ buf, other }) do
      if api.nvim_buf_is_valid(id) then
        api.nvim_buf_delete(id, { force = true })
      end
    end
    other = nil
    vim.fn.delete(path)
  end)

  local function set(mode, entries)
    if mode == "qflist" then
      vim.fn.setqflist({}, " ", { items = entries })
    else
      vim.fn.setloclist(win, {}, " ", { items = entries })
    end
  end

  local function native(mode, index)
    vim.cmd(("silent %s %d"):format(mode == "qflist" and "cc" or "ll", index))
    return api.nvim_win_get_cursor(win)
  end

  local function open(mode)
    view = Trouble.open({ mode = mode, focus = true, follow = false, auto_refresh = false, auto_preview = false })
    assert(vim.wait(1500, function()
      return view:is_open() and api.nvim_get_current_win() == view.win.win
    end))
    api.nvim_win_set_cursor(view.win.win, { api.nvim_buf_line_count(view.win.buf), 0 })
    return view:at().item
  end

  for _, mode in ipairs({ "qflist", "loclist" }) do
    for _, vcol in ipairs({ 1, 0 }) do
      it(("matches native %s Enter and preview with vcol=%d"):format(mode, vcol), function()
        set(mode, { { bufnr = buf, lnum = 1, col = 9, end_col = 15, vcol = vcol, text = "one" } })
        local expected = native(mode, 1)
        assert.same({ 1, vcol == 1 and 1 or 8 }, expected)
        api.nvim_win_set_cursor(win, { 3, 0 })
        local item = open(mode)
        assert.same(expected, item.pos)
        assert.same({ vcol == 1 and "TARGET" or "bcdefg" }, preview_text(view, item, expected))
        assert.same({ 3, 0 }, api.nvim_win_get_cursor(win))
        vim.cmd.normal(vim.keycode("<CR>"))
        assert(vim.wait(1000, function()
          return api.nvim_get_current_win() == win
        end))
        assert.equals(buf, api.nvim_get_current_buf())
        assert.same(expected, api.nvim_win_get_cursor(win))
      end)
    end

    it("matches " .. mode .. " across variable tabs, wide cells, combining marks and missing columns", function()
      vim.bo[buf].tabstop, vim.bo[buf].vartabstop = 3, "4,6"
      local entries, expected = {}, {}
      local coordinates = {
        { 1, 5 }, -- a non-default first tab stop on 0.12
        { 2, 2 },
        { 2, 4 },
        { 2, 5 }, -- inside wide cells
        { 2, 6 },
        { 2, 7 },
        { 2, 40 }, -- combining marks and past EOL
        { 3, 0 },
        { 4, 4 },
        { 4, 11 },
      }
      for _, p in ipairs(coordinates) do
        entries[#entries + 1] = { bufnr = buf, lnum = p[1], col = p[2], vcol = 1, text = tostring(#entries + 1) }
      end
      set(mode, entries)
      for i = 1, #entries do
        expected[i] = native(mode, i)
      end
      open(mode)
      local items = view:flatten()
      assert.equals(#entries, #items)
      for _, item in ipairs(items) do
        local pos = expected[tonumber(item.text)]
        assert.same(pos, item.pos)
        assert(view:jump(item))
        assert.same(pos, api.nvim_win_get_cursor(win))
      end
    end)

    it("rechecks edits before a " .. mode .. " split without moving the original window", function()
      set(mode, { { bufnr = buf, lnum = 1, col = 9, end_lnum = 2, end_col = 7, vcol = 1, text = "range" } })
      local item = open(mode)
      assert.same({ "TARGETabcdefghij", "你é🙂é" }, preview_text(view, item, { 1, 1 }))
      api.nvim_buf_set_lines(buf, 0, 1, false, { "ab\tunsaved" })
      assert.same({ "unsaved", "你é🙂é" }, preview_text(view, item, { 1, 3 }))
      view:close_preview()
      local original = api.nvim_win_get_cursor(win)
      vim.cmd.normal(vim.keycode(mode == "qflist" and "<C-s>" or "<C-v>"))
      assert(vim.wait(1000, function()
        return api.nvim_get_current_buf() == buf
      end))
      assert.is_not_equal(win, api.nvim_get_current_win())
      assert.same({ 1, 3 }, api.nvim_win_get_cursor(0))
      assert.same(original, api.nvim_win_get_cursor(win))
      assert.equals("ab\tunsaved", api.nvim_get_current_line())
      assert.is_true(vim.bo.modified)
    end)
  end

  it("keeps the owning location list and tab when the target options change", function()
    set("loclist", { { bufnr = buf, lnum = 1, col = 9, vcol = 1, text = "original" } })
    vim.bo[buf].vartabstop = "0"
    vim.bo[buf].tabstop = 4
    local expected = native("loclist", 1)
    vim.bo[buf].tabstop = 8
    local item = open("loclist")
    vim.cmd("tabnew")
    other = api.nvim_get_current_buf()
    vim.fn.setloclist(0, { { bufnr = other, lnum = 1, col = 2, text = "other" } })
    local second = api.nvim_get_current_win()
    api.nvim_set_current_tabpage(tab)
    vim.bo[buf].tabstop = 4
    assert(view:jump(item))
    assert.equals(win, api.nvim_get_current_win())
    assert.same(expected, api.nvim_win_get_cursor(win))
    assert.equals("original", vim.fn.getloclist(win)[1].text)
    assert.equals("other", vim.fn.getloclist(second)[1].text)
    vim.cmd("tabclose! #")
  end)

  it("uses a separate endpoint on the last row and includes its final character", function()
    set("qflist", { { bufnr = buf, lnum = 1, col = 9, end_lnum = 2, end_col = 8, vcol = 1, text = "to end" } })
    local item = open("qflist")
    assert.same({ 2, #"你é🙂éZ" }, item.end_pos)
    assert.same({ "TARGETabcdefghij", "你é🙂éZ" }, preview_text(view, item, { 1, 1 }))
  end)

  it("previews an unloaded file without opening it and resolves its current bytes on jump", function()
    vim.fn.writefile({ "\tTARGETabcdefghij" }, path)
    api.nvim_buf_set_name(buf, path .. ".old")
    other = vim.fn.bufadd(path)
    set("qflist", { { bufnr = other, lnum = 1, col = 9, end_col = 15, vcol = 1, text = "disk" } })
    local item = open("qflist")
    assert.same({ 1, 1 }, item.pos)
    assert.same({ 1, 7 }, item.end_pos)
    assert.is_false(api.nvim_buf_is_loaded(other))
    assert.same({ "TARGET" }, preview_text(view, item, { 1, 1 }))
    assert.is_false(api.nvim_buf_is_loaded(other))
    view:close_preview()
    vim.fn.writefile({ "new\tTARGETabcdefghij" }, path)
    assert(view:jump(item))
    assert.equals(other, api.nvim_get_current_buf())
    assert.same({ 1, 4 }, api.nvim_win_get_cursor(win))
  end)

  it("lets a search pattern override numeric columns and highlights the entire matched character", function()
    set("loclist", { { bufnr = buf, pattern = "éZ", lnum = 1, col = 9, vcol = 1, text = "pattern" } })
    local expected = native("loclist", 1)
    local item = open("loclist")
    assert.same({ "é" }, preview_text(view, item, expected))
    assert(view:jump(item))
    assert.same(expected, api.nvim_win_get_cursor(win))
  end)
end)
