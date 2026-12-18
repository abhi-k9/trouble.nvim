local api = vim.api
local Item = require("trouble.item")
local Preview = require("trouble.view.preview")

describe("preview filetype detection", function()
  local root, path, item, buffers
  local start, ignore

  before_each(function()
    root = vim.fn.tempname()
    vim.fn.mkdir(root, "p")
    path = root .. "/runner"
    item = Item.new({ source = "test", filename = path })
    buffers = {}
    start = vim.treesitter.start
    ignore = vim.g.ft_ignore_pat
  end)

  after_each(function()
    vim.treesitter.start = start
    vim.g.ft_ignore_pat = ignore
    for _, buf in ipairs(buffers) do
      if api.nvim_buf_is_valid(buf) then
        api.nvim_buf_delete(buf, { force = true })
      end
    end
    vim.fn.delete(root, "rf")
  end)

  local function scratch(line)
    local buf = api.nvim_create_buf(false, true)
    table.insert(buffers, buf)
    api.nvim_buf_set_lines(buf, 0, -1, false, { line })
    return buf
  end

  local function preview(line)
    vim.fn.writefile({ line }, path)
    local buf = Preview.create(item, { scratch = true })
    assert.is_number(buf)
    table.insert(buffers, buf)
    return buf
  end

  it("does not infer a result's language from the focused buffer", function()
    api.nvim_buf_call(scratch("#!/bin/sh"), function()
      assert.is_nil(item:get_lang())
      assert.is_nil(item:get_ft()) -- a cached miss still returns nil
      local ts = Item.new({ source = "test", filename = path .. ".ts" })
      assert.equals("typescript", ts:get_ft())
    end)
  end)

  it("uses fresh preview contents even after rendering the same path", function()
    -- Observe the language requested by the preview without needing installed parsers.
    local languages = {}
    vim.treesitter.start = function(buf, lang)
      languages[buf] = lang
    end
    item:get_lang()
    local first = preview("#!/usr/bin/env python3")
    assert.equals("python", languages[first])
    api.nvim_buf_delete(first, { force = true })
    local second = preview("#!/bin/sh")
    assert.equals(vim.treesitter.language.get_lang("sh"), languages[second])
    assert.is_nil(item:get_ft())
  end)

  it("prefers the actual loaded target and its user-selected filetype", function()
    local target = scratch("#!/bin/sh")
    vim.bo[target].filetype = "lua"
    local loaded = Item.new({ source = "test", filename = path, buf = target })
    assert.equals("lua", loaded:get_ft(scratch("#!/usr/bin/env python3")))
  end)

  it("can preview unrecognized text before filetype initialization", function()
    vim.g.ft_ignore_pat = nil
    local buf = preview("plain text with no extension")
    assert.is_nil(item:get_ft(buf))
    assert.is_true(api.nvim_buf_is_loaded(buf))
  end)
end)
