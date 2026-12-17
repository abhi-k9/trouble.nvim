local Path = require("trouble.path")
local Render = require("trouble.view.render")
local Util = require("trouble.util")

---@alias trouble.Preview {item:trouble.Item, view:trouble.View, win:number, buf: number, close:fun()}

local M = {}
M.preview = nil ---@type trouble.Preview?

---@param view? trouble.View
function M.is_open(view)
  return M.preview ~= nil and (not view or M.preview.view == view)
end

function M.is_win(win)
  return M.preview and M.preview.win == win
end

function M.item()
  return M.preview and M.preview.item
end

---@param view? trouble.View
function M.close(view)
  local preview = M.preview
  if not preview or (view and preview.view ~= view) then
    return
  end
  M.preview = nil
  Render.reset(preview.buf)
  preview.close()
end

--- Create a preview buffer for an item.
--- If the item has a loaded buffer, use that,
--- otherwise create a new buffer.
---@param item trouble.Item
---@param opts? {scratch?:boolean}
function M.create(item, opts)
  opts = opts or {}

  local buf = Path.buffer(item)
  local path = Path.key(item)
  if not buf and rawget(item, "_unnamed") then
    return
  end
  if buf and vim.api.nvim_buf_is_loaded(buf) then
    return buf
  end
  if vim.fn.isdirectory(path) == 1 then
    return
  end
  if opts.scratch and not Path.is_uri(path) then
    buf = buf or Path.loaded()[path]
    if buf and vim.api.nvim_buf_is_loaded(buf) then
      return buf
    end
    -- Read first. A failed preview never enters a window to trigger bufhidden.
    local lines = Util.get_lines({ path = path, buf = buf })
    if not lines then
      return
    end
    buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = "wipe"
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    local ft = item:get_ft(buf)
    if ft then
      local lang = vim.treesitter.language.get_lang(ft)
      if not pcall(vim.treesitter.start, buf, lang) then
        vim.bo[buf].syntax = ft
      end
    end
  else
    buf = Path.load(item)
    if buf then
      vim.bo[buf].buflisted = true
    end
  end
  return buf
end

---@param view trouble.View
---@param item trouble.Item
---@param opts? {scratch?:boolean}
function M.open(view, item, opts)
  -- A wipeout can retire the preview buffer while the result survives.
  -- A different live buffer with the same label must get its own preview.
  local quickfix = item.source == "qf" and item.item.lnum
  local current = M.preview
  if current then
    local buf = Path.buffer(item)
    if
      current.view ~= view
      or not vim.api.nvim_buf_is_loaded(current.buf)
      or not vim.api.nvim_win_is_valid(current.win)
      or Path.key(current.item) ~= Path.key(item)
      or (buf and vim.api.nvim_buf_is_loaded(buf) and buf ~= current.buf)
    then
      M.close()
    elseif current.item == item and not quickfix then
      return
    end
  end

  if not M.preview then
    local buf = M.create(item, opts)
    if not buf then
      return
    end

    M.preview = M.preview_win(buf, view)

    M.preview.buf = buf
  end
  M.preview.item = item

  Render.reset(M.preview.buf)

  local pos, finish = item.pos, item.end_pos
  if quickfix then
    pos, finish = require("trouble.sources.qf").positions(item.item, M.preview.buf)
    if not pos then
      M.close(view)
      return
    end
    finish = finish or pos
  end
  local end_pos = { finish[1], finish[2] }
  if end_pos[1] == pos[1] and end_pos[2] == pos[2] then
    -- A point highlight must cover the complete character at the cursor.
    local width = 1
    if quickfix then
      local line = vim.api.nvim_buf_get_lines(M.preview.buf, pos[1] - 1, pos[1], false)[1] or ""
      width = math.max(1, #vim.fn.matchstr(line, ".", pos[2]))
    end
    end_pos[2] = pos[2] + width
  end

  -- highlight the line
  Util.set_extmark(M.preview.buf, Render.ns, pos[1] - 1, 0, {
    end_row = end_pos[1],
    hl_group = "CursorLine",
    hl_eol = true,
    strict = false,
    priority = 150,
  })

  -- highlight the range
  Util.set_extmark(M.preview.buf, Render.ns, pos[1] - 1, pos[2], {
    end_row = end_pos[1] - 1,
    end_col = end_pos[2],
    hl_group = "TroublePreview",
    strict = false,
    priority = 160,
  })
  local _, source = require("trouble.sources").get(item.source)
  if source and source.preview then
    source.preview(item, M.preview)
  end

  -- no autocmds should be triggered. So LSP's etc won't try to attach in the preview
  Util.noautocmd(function()
    if pcall(vim.api.nvim_win_set_cursor, M.preview.win, pos) then
      vim.api.nvim_win_call(M.preview.win, function()
        vim.cmd("norm! zzzv")
      end)
    end
  end)

  return item
end

---@param buf number
---@param view trouble.View
function M.preview_win(buf, view)
  if view.opts.preview.type == "main" then
    local main = view:main()
    if not main then
      Util.debug("No main window")
      return
    end
    view.preview_win.opts.win = main.win
  else
    view.preview_win.opts.win = view.win.win
  end

  view.preview_win:open()
  Util.noautocmd(function()
    view.preview_win:set_buf(buf)
    view.preview_win:set_options("win")
    vim.w[view.preview_win.win].trouble_preview = true
  end)

  return {
    view = view,
    win = view.preview_win.win,
    close = function()
      view.preview_win:close()
    end,
  }
end

return M
