local api = vim.api
local Cache = require("trouble.cache")
local Lsp = require("trouble.sources.lsp")
local Promise = require("trouble.promise")
local Section = require("trouble.view.section")

-- Hold the protocol boundary in memory. Each test controls response order
-- while exercising the actual range conversion, caches and refresh lifecycle.
describe("LSP result lifecycle", function()
  local buf, uri
  local client = { id = 1, name = "test", offset_encoding = "utf-16" }
  local request, get_clients = Lsp.request, vim.lsp.get_clients

  local function range(row)
    return { start = { line = row - 1, character = 0 }, ["end"] = { line = row - 1, character = 1 } }
  end

  before_each(function()
    vim.cmd("new")
    buf = api.nvim_get_current_buf()
    api.nvim_buf_set_name(buf, vim.fn.tempname() .. ".lua")
    uri = require("trouble.util").uri.from_buf(buf)
    api.nvim_buf_set_lines(buf, 0, -1, false, { "first", "second" })
  end)

  after_each(function()
    Lsp.request, vim.lsp.get_clients = request, get_clients
    Cache.symbols:clear()
    Cache.locations:clear()
    api.nvim_buf_delete(buf, { force = true })
  end)

  it("keeps a successful response when a second client declines the request", function()
    vim.lsp.get_clients = function()
      return {
        vim.tbl_extend("force", client, {
          request = function(_, _, _, handler)
            handler(nil, { { uri = uri, range = range(2) } })
            return true, 1
          end,
        }),
        {
          id = 2,
          offset_encoding = "utf-16",
          request = function()
            return false
          end,
        },
      }
    end
    local section = Section.new({ source = "lsp.references", groups = {} }, { throttle = {} })
    local pending = section:refresh()
    assert(vim.wait(500, function()
      return not pending:is_pending()
    end))
    assert.equals(1, #section.items)
    assert.equals("second", section.items[1].text)
  end)

  it("preserves newer symbols across an edit and reversed replies", function()
    local replies = {}
    Lsp.request = function()
      return Promise.new(function(resolve)
        replies[#replies + 1] = resolve
      end)
    end
    local function reply(index, name)
      replies[index]({ { client = client, result = { { name = name, kind = 12, range = range(1) } } } })
    end
    local function query()
      local names = {}
      Lsp.get.document_symbols(function(items)
        for i, item in ipairs(items) do
          names[i] = item.symbol.name
        end
      end)
      return names
    end
    query()
    api.nvim_buf_set_lines(buf, 0, 1, false, { "changed" })
    api.nvim_exec_autocmds("TextChanged", { buffer = buf })
    local second = query()
    reply(2, "new")
    reply(1, "old")
    assert.same({ "new" }, second)
    assert.same({ "new" }, query())
    assert.equals(2, #replies)
  end)

  it("retires a pending symbol snapshot even if the text has not changed", function()
    local reply
    Lsp.request = function()
      return Promise.new(function(resolve)
        reply = resolve
      end)
    end
    local received
    Lsp.get.document_symbols(function(items)
      received = items
    end)
    Cache.symbols[buf] = nil -- Client detach retires the buffer's snapshot.
    reply({ { client = client, result = { { name = "old", kind = 12, range = range(1) } } } })
    assert.same({}, received)
    assert.is_nil(Cache.symbols[buf])
  end)

  it("does not populate a shared cache after the requesting section stops", function()
    local reply
    Lsp.request = function()
      return Promise.new(function(resolve)
        reply = resolve
      end)
    end
    local section = Section.new({ source = "lsp.document_symbols", groups = {} }, { throttle = {} })
    section:refresh()
    section:stop()
    reply({ { client = client, result = { { name = "late", kind = 12, range = range(1) } } } })
    assert.is_nil(Cache.symbols[buf] and Cache.symbols[buf].items)
  end)

  it("skips the second call hierarchy request when the section has stopped", function()
    local reply, requests = nil, 0
    Lsp.request = function()
      requests = requests + 1
      return Promise.new(function(resolve)
        reply = resolve
      end)
    end
    local section = Section.new({ source = "lsp.incoming_calls", groups = {} }, { throttle = {} })
    section:refresh()
    section:stop()
    reply({ { client = client, result = { { name = "caller", kind = 12, uri = uri, range = range(1) } } } })
    assert.equals(1, requests)
  end)

  it("filters all references before applying the display limit", function()
    local lines, locations = {}, {}
    for i = 1, 201 do
      lines[i] = "match " .. i
      locations[i] = { uri = uri, range = range(i) }
    end
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    Lsp.request = function()
      return Promise.resolve({ { client = client, result = locations } })
    end
    local section = Section.new({
      source = "lsp.references",
      groups = {},
      max_items = 1,
      filter = {
        function(item)
          return item.pos[1] >= 200
        end,
      },
    }, { throttle = {}, params = { include_current = true } })
    local pending = section:refresh()
    assert(vim.wait(500, function()
      return not pending:is_pending()
    end))
    assert.equals(2, #section.items)
    assert.equals(201, section.items[2].pos[1])
    assert.equals(1, section.node:count())
  end)
end)

describe("LSP file locations", function()
  local path, buf
  local deprecate = vim.deprecate

  after_each(function()
    vim.deprecate = deprecate
    if buf and api.nvim_buf_is_valid(buf) then
      api.nvim_buf_delete(buf, { force = true })
    end
    vim.fn.delete(path)
  end)

  it("reads escaped URIs from disk and unsaved text without deprecated aliases", function()
    path = vim.fn.tempname() .. " % # é.lua"
    vim.fn.writefile({ "🙂a disk" }, path)
    local loc = {
      uri = (vim.uri and vim.uri.from_fname or vim.uri_from_fname)(path),
      range = { start = { line = 0, character = 2 }, ["end"] = { line = 0, character = 3 } },
    }
    local aliases = {}
    vim.deprecate = function(name, ...)
      if name:find("^vim%.uri_") then
        aliases[name] = true
      end
      return deprecate(name, ...)
    end
    local function read(expected)
      local item = Lsp.locations_to_ranges({ offset_encoding = "utf-16" }, { loc })[loc]
      buf = item.buf
      assert.equals(expected, item.line)
      assert.same({ 1, 4 }, item.pos)
      assert.same({ 1, 5 }, item.end_pos)
    end
    read("🙂a disk")
    assert.is_false(api.nvim_buf_is_loaded(buf))
    vim.fn.bufload(buf)
    api.nvim_buf_set_lines(buf, 0, -1, false, { "🙂b unsaved" })
    read("🙂b unsaved")
    assert.same({}, aliases)
  end)
end)
