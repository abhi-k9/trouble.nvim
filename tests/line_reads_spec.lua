local api = vim.api
local Item = require("trouble.item")
local Util = require("trouble.util")

describe("sparse text extraction", function()
  it("reads each consecutive run once even for repeated matches", function()
    local buf = api.nvim_create_buf(false, true)
    api.nvim_buf_set_lines(buf, 0, -1, false, { "one", "two", "three", "four", "five" })
    local get_lines, calls = api.nvim_buf_get_lines, {}
    api.nvim_buf_get_lines = function(id, first, last, strict)
      calls[#calls + 1] = { first, last }
      return get_lines(id, first, last, strict)
    end
    local rows = { 5, 2, 1, 2, 5 }
    local ok, lines = pcall(Util.get_lines, { buf = buf, rows = rows })
    api.nvim_buf_get_lines = get_lines
    api.nvim_buf_delete(buf, { force = true })
    assert(ok, lines)
    assert.same({ "one", "two", [5] = "five" }, lines)
    assert.same({ { 0, 2 }, { 4, 5 } }, calls)
    assert.same({ 5, 2, 1, 2, 5 }, rows)
  end)

  it("keeps single-line ranges independent of other items in the same file", function()
    local buf = api.nvim_create_buf(false, true)
    api.nvim_buf_set_lines(buf, 0, -1, false, { "one", "two", "three" })
    local function span()
      return Item.new({ buf = buf, source = "test", pos = { 1, 1 }, end_pos = { 3, 2 } })
    end
    local first, multi = span(), span()
    local second = Item.new({ buf = buf, source = "test", pos = { 2, 0 }, end_pos = { 2, 3 } })
    Item.add_text({ first, second })
    Item.add_text({ multi }, { multiline = true })
    api.nvim_buf_delete(buf, { force = true })
    assert.equals("ne", first.text)
    assert.equals("two", second.text)
    assert.equals("ne\ntwo\nth", multi.text)
  end)

  it("stops early and handles CRLF split across short reads", function()
    -- Limit each read independently of the implementation's chunk size.
    local path = vim.fn.tempname()
    vim.fn.writefile({ "abc\r", "some text\r", "last", string.rep("x", 100) }, path, "b")
    local read, bytes = vim.uv.fs_read, 0
    vim.uv.fs_read = function(fd, size, offset)
      local chunk = read(fd, math.min(4, size), offset)
      bytes = bytes + #chunk
      return chunk
    end
    local ok, selected = pcall(Util.get_lines, { path = path, rows = { 2, 1, 2 } })
    vim.uv.fs_read = read
    local full = Util.get_lines({ path = path })
    local missing = Util.get_lines({ path = path, rows = { 9 } })
    vim.fn.delete(path)
    assert(ok, selected)
    assert.same({ "abc", "some text" }, selected)
    assert(bytes < 100)
    assert.same({ "abc", "some text", "last", string.rep("x", 100) }, full)
    assert.same({ [9] = "" }, missing)
  end)
end)

describe("special file handling", function()
  it("does not open a pipe for a scratch read or a jump", function()
    local path = vim.fn.tempname()
    local buf = vim.fn.bufadd(path)
    local stat, open = vim.uv.fs_stat, vim.uv.fs_open
    local opens = 0
    vim.uv.fs_stat = function(name, ...)
      if name == path then
        return { type = "fifo" }
      end
      return stat(name, ...)
    end
    vim.uv.fs_open = function(name, ...)
      if name == path then
        opens = opens + 1
        return nil
      end
      return open(name, ...)
    end
    local ok, result = pcall(function()
      Util.get_lines({ path = path })
      return require("trouble.path").load(Item.new({ source = "test", buf = buf }))
    end)
    vim.uv.fs_stat, vim.uv.fs_open = stat, open
    api.nvim_buf_delete(buf, { force = true })
    assert(ok, result)
    assert.equals(0, opens)
    assert.is_nil(result)
  end)
end)
