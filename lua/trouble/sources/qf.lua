---@diagnostic disable: inject-field
local Item = require("trouble.item")

---Represents an item in a Neovim quickfix/loclist.
---@class qf.item
---@field bufnr? number The buffer number where the item originates.
---@field filename? string
---@field lnum number The start line number for the item.
---@field end_lnum? number The end line number for the item.
---@field pattern string A pattern related to the item. It can be a search pattern or any relevant string.
---@field col? number The column number where the item starts.
---@field end_col? number The column number where the item ends.
---@field module? string Module information (if any) associated with the item.
---@field nr? number A unique number or ID for the item.
---@field text? string A description or message related to the item.
---@field type? string The type of the item. E.g., "W" might stand for "Warning".
---@field valid number A flag indicating if the item is valid (1) or not (0).
---@field user_data? any Any user data associated with the item.
---@field vcol? number Visual column number. Indicates if the column number is a visual column number (when set to 1) or a byte index (when set to 0).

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

---@param opts? {win:number}
function M.get_list(opts)
  opts = opts or {}
  local list = opts.win == nil and vim.fn.getqflist({ all = true }) or vim.fn.getloclist(opts.win, { all = true })
  ---@cast list {items?:qf.item[]}?

  local ret = {} ---@type trouble.Item[]
  for _, item in pairs(list and list.items or {}) do
    -- Quickfix uses one-based columns and zero for an unspecified position.
    -- Pattern entries may acquire a line only after the file is loaded.
    local row = item.lnum == 0 and 1 or item.lnum
    local col = (item.col == 0 and 1 or item.col) - 1
    local has_buf = item.bufnr and item.bufnr > 0
    if has_buf and item.lnum == 0 and item.pattern ~= "" and vim.api.nvim_buf_is_loaded(item.bufnr) then
      local pos = M.find_pattern(item.bufnr, item.pattern)
      if pos then
        row, col = pos[1], pos[2]
      end
    end
    local end_row = item.end_lnum == 0 and row or item.end_lnum
    local end_col = item.end_col == 0 and col or (item.end_col - 1)

    if item.valid == 1 and (has_buf or item.filename) then
      ret[#ret + 1] = Item.new({
        pos = { row, col },
        end_pos = { end_row, end_col },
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
