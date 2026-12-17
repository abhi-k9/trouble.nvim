---@diagnostic disable: inject-field
local Item = require("trouble.item")
local Path = require("trouble.path")
local Util = require("trouble.util")

---Represents an item in a Neovim quickfix/loclist.
---@class qf.item
---@field bufnr number The buffer number where the item originates.
---@field filename? string
---@field lnum number The start line number for the item.
---@field end_lnum number The end line number for the item.
---@field pattern string A pattern related to the item. It can be a search pattern or any relevant string.
---@field col number The column number where the item starts.
---@field end_col number The column number where the item ends.
---@field module? string Module information (if any) associated with the item.
---@field nr? number A unique number or ID for the item.
---@field text? string A description or message related to the item.
---@field type? string The type of the item. E.g., "W" might stand for "Warning".
---@field valid number A flag indicating if the item is valid (1) or not (0).
---@field user_data? any Any user data associated with the item.
---@field vcol number 1 for screen cells, 0 for bytes. Applies to col and end_col.

---@class trouble.Source.qf: trouble.Source
local M = {}

M.config = {
  modes = {
    qflist = {
      desc = "Quickfix List",
      events = {
        "QuickFixCmdPost",
        { event = "TextChanged", main = true },
      },
      source = "qf.qflist",
      groups = {
        { "filename", format = "{file_icon} {filename} {count}" },
      },
      sort = { "severity", "filename", "pos", "message" },
      format = "{severity_icon|item.type:DiagnosticSignWarn} {text:ts} {pos}",
    },
    loclist = {
      desc = "Location List",
      events = {
        "BufEnter",
        { event = "TextChanged", main = true },
      },
      source = "qf.loclist",
      groups = {
        { "filename", format = "{file_icon} {filename} {count}" },
      },
      sort = { "severity", "filename", "pos", "message" },
      format = "{severity_icon|item.type:DiagnosticSignWarn} {text:ts} {pos}",
    },
  },
}
M.config.modes.quickfix = M.config.modes.qflist

local severities = {
  E = vim.diagnostic.severity.ERROR,
  W = vim.diagnostic.severity.WARN,
  I = vim.diagnostic.severity.INFO,
  H = vim.diagnostic.severity.HINT,
  N = vim.diagnostic.severity.HINT,
}

-- Quickfix is shared across windows. A location list belongs to the editor
-- window, which Section:main_call makes current while invoking this getter.
M.get = {
  qflist = function(cb)
    cb(M.get_list())
  end,
  loclist = function(cb)
    cb(M.get_list({ win = vim.api.nvim_get_current_win() }))
  end,
}

-- Neovim 0.13 matches compiler output by counting fixed eight-cell tab
-- stops in qf_screen_col_to_idx(). 0.12 uses the target's local tab stops.
local fixed_tabs = vim.fn.has("nvim-0.13") == 1
local char_width = fixed_tabs and vim.api.nvim_strwidth or vim.fn.strdisplaywidth

local function tab_width(buf, cell)
  if fixed_tabs then
    return 8 - cell % 8
  end
  local width, start = vim.bo[buf].tabstop, 0
  for size in vim.bo[buf].vartabstop:gmatch("%d+") do
    if size == "0" then -- vartabstop=0 disables variable stops
      break
    end
    width = tonumber(size)
    if start + width > cell then
      return start + width - cell
    end
    start = start + width
  end
  return width - (cell - start) % width
end

-- The cursor lands on the character containing a cell, including the
-- interior of a tab or wide character. An exclusive endpoint may reach EOL.
local function byte_col(buf, line, column, endpoint)
  local target = column - 1
  if not line:find("[^ -~]") then
    return math.min(target, endpoint and #line or math.max(0, #line - 1))
  end

  local cell, byte, last = 0, 0, 0
  -- Limit work on long lines. Both functions keep combining marks with
  -- their base character so the returned byte never splits a grapheme.
  local prefix = vim.fn.strcharpart(line, 0, target + 1, true)
  for _, char in ipairs(vim.fn.split(prefix, "\\zs")) do
    cell = cell + (char == "\t" and tab_width(buf, cell) or char_width(char))
    if cell > target then
      return byte
    end
    last, byte = byte, byte + #char
  end
  return endpoint and byte or last
end

-- Resolve against a snapshot for sorting and display, then the actual
-- preview or jump buffer for navigation. Keep the provider coordinates
-- untouched so a new edit can change the byte offsets in either direction.
---@param entry qf.item
---@param buf number
---@param lines? table<number, string>
---@return trouble.Pos?, trouble.Pos?
function M.positions(entry, buf, lines)
  if entry.pattern ~= "" then
    if vim.api.nvim_buf_is_loaded(buf) then
      return M.find_pattern(buf, entry.pattern)
    end
    return
  end

  local row = math.max(1, entry.lnum)
  local end_row = entry.end_lnum > 0 and entry.end_lnum or row
  local function get_line(r)
    if lines then
      return lines[r] or ""
    end
    return vim.api.nvim_buf_get_lines(buf, r - 1, r, false)[1] or ""
  end

  local col = entry.col - 1
  if entry.col == 0 then
    -- :cc and :ll use the first non-blank, or the last byte of a blank line.
    local line = get_line(row)
    col = (line:find("[^ \t]") or math.max(1, #line)) - 1
  elseif entry.vcol == 1 and entry.col > 1 then
    col = byte_col(buf, get_line(row), entry.col, false)
  end
  local end_col = col
  if entry.end_col > 0 then
    end_col = entry.end_col - 1
    if entry.vcol == 1 and entry.end_col > 1 then
      end_col = byte_col(buf, get_line(end_row), entry.end_col, true)
    end
  end
  return { row, col }, { end_row, end_col }
end

-- Batch sparse reads per target for visual ranges. An unspecified column
-- needs indentation only once the buffer is loaded. Never activate a URI
-- handler or open a special file just to render the list.
local function column_lines(entries)
  local rows = {}
  for _, entry in ipairs(entries) do
    local buf = entry.bufnr
    local visual = entry.vcol == 1 and (entry.col > 1 or entry.end_col > 1)
    if
      entry.valid == 1
      and buf > 0
      and entry.pattern == ""
      and (visual or (entry.col == 0 and vim.api.nvim_buf_is_loaded(buf)))
    then
      rows[buf] = rows[buf] or {}
      table.insert(rows[buf], math.max(1, entry.lnum))
      if entry.vcol == 1 and entry.end_col > 1 and entry.end_lnum > 0 then
        table.insert(rows[buf], entry.end_lnum)
      end
    end
  end
  local lines = {}
  for buf, requested in pairs(rows) do
    if vim.api.nvim_buf_is_loaded(buf) then
      lines[buf] = Util.get_lines({ buf = buf, rows = requested })
    else
      local path = vim.api.nvim_buf_get_name(buf)
      local stat = path ~= "" and not Path.is_uri(path) and vim.uv.fs_stat(path)
      if stat and stat.type == "file" then
        lines[buf] = Util.get_lines({ path = path, rows = requested })
      end
    end
  end
  return lines
end

---@param opts? {win:number}
function M.get_list(opts)
  opts = opts or {}
  local list = opts.win == nil and vim.fn.getqflist({ all = true }) or vim.fn.getloclist(opts.win, { all = true })
  ---@cast list {items?:qf.item[]}?

  local entries = list and list.items or {}
  local lines = column_lines(entries)
  local empty = {}
  local ret = {} ---@type trouble.Item[]
  for _, item in ipairs(entries) do
    if item.valid == 1 and (item.bufnr > 0 or item.filename) then
      local pos, end_pos = M.positions(item, item.bufnr, lines[item.bufnr] or empty)
      ret[#ret + 1] = Item.new({
        pos = pos,
        end_pos = end_pos,
        text = item.text,
        severity = severities[item.type] or 0,
        buf = item.bufnr,
        filename = item.filename,
        item = item,
        source = "qf",
      })
    elseif item.valid ~= 1 and #ret > 0 and ret[#ret].item.text and item.text then
      -- Errorformat can emit continuation lines without a jump target.
      ret[#ret].item.text = ret[#ret].item.text .. "\n" .. item.text
    end
  end
  Item.add_id(ret, { "severity" })
  Item.add_text(ret, { mode = "full" })
  return ret
end

function M.find_pattern(buf, pattern)
  return vim.api.nvim_buf_call(buf, function()
    local view = vim.fn.winsaveview()
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    local ok, match = pcall(vim.fn.searchpos, pattern, "cnW")
    vim.fn.winrestview(view)
    if ok and match[1] > 0 then
      return { match[1], match[2] - 1 }
    end
  end)
end

return M
