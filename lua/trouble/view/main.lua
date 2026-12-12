local Preview = require("trouble.view.preview")

---@class trouble.Main
---@field win number
---@field buf number
---@field filename string
---@field cursor trouble.Pos

local M = {}

-- Track the last editing window so a source still sees its file and cursor
-- when the user focuses Trouble. Pinned views pass their saved window to get().
function M.setup()
  local group = vim.api.nvim_create_augroup("trouble.main", { clear = true })
  vim.api.nvim_create_autocmd({ "BufEnter", "WinEnter" }, {
    group = group,
    callback = function()
      local win = vim.api.nvim_get_current_win()
      local buf = vim.api.nvim_win_get_buf(win)
      if M._valid(win, buf) then
        M.set(M._info(win))
      end
    end,
  })
  M.set(M._find())
end

---@param main trouble.Main
function M.set(main)
  vim.t.trouble_main_win = main and main.win
end

function M._valid(win, buf)
  if not win or not buf then
    return false
  end
  if not vim.api.nvim_win_is_valid(win) or not vim.api.nvim_buf_is_valid(buf) then
    return false
  end
  if vim.api.nvim_win_get_buf(win) ~= buf then
    return false
  end
  if Preview.is_win(win) or vim.w[win].trouble then
    return false
  end
  if vim.api.nvim_win_get_config(win).relative ~= "" then
    return false
  end
  if vim.bo[buf].buftype ~= "" then
    return false
  end
  return true
end

---@private
function M._find()
  local wins = vim.api.nvim_tabpage_list_wins(0)
  table.insert(wins, 1, vim.api.nvim_get_current_win())
  for _, win in ipairs(wins) do
    local b = vim.api.nvim_win_get_buf(win)
    if M._valid(win, b) then
      return M._info(win)
    end
  end
end

---@private
---@return trouble.Main
function M._info(win)
  local b = vim.api.nvim_win_get_buf(win)
  return {
    win = win,
    buf = b,
    filename = vim.fs.normalize(vim.api.nvim_buf_get_name(b)),
    cursor = vim.api.nvim_win_get_cursor(win),
  }
end

---@param main? trouble.Main
---@return trouble.Main?
function M.get(main)
  local win = vim.t.trouble_main_win
  if not main and win and vim.api.nvim_win_is_valid(win) then
    main = M._info(win)
  end
  if
    not main
    or not M._valid(main.win, main.buf)
    or vim.api.nvim_win_get_tabpage(main.win) ~= vim.api.nvim_get_current_tabpage()
  then
    main = M._find()
  end
  -- Always return a main window even if it is not valid
  main = main or M._info(vim.api.nvim_get_current_win())
  main.cursor = vim.api.nvim_win_get_cursor(main.win)
  return main
end

return M
