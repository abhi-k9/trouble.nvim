local Config = require("trouble.config")
local Util = require("trouble.util")
local View = require("trouble.view")

---@class trouble.api: trouble.actions
local M = {}

--- Finds all open views matching the filter.
---@param opts? trouble.Config|string
---@param filter? trouble.View.filter
---@return trouble.View[], trouble.Config
function M._find(opts, filter)
  opts = Config.get(opts)
  if opts.mode == "last" then
    opts.mode = M.last_mode
    opts = Config.get(opts)
  end
  if opts.mode then
    vim.t.trouble_last_mode = opts.mode
  end
  filter = filter or { open = true, mode = opts.mode }
  return vim.tbl_map(function(v)
    return v.view
  end, View.get(filter)), opts
end

--- Finds the last open view matching the filter.
---@param opts? trouble.Mode|string
---@param filter? trouble.View.filter
---@return trouble.View?, trouble.Mode
function M._find_last(opts, filter)
  local views, _opts = M._find(opts, filter)
  ---@cast _opts trouble.Mode
  return views[#views], _opts
end

-- Open a mode in the current tab. Reuse the latest matching view unless
-- `new = true`. Set `focus = true` to move into the results window.
---@param opts? trouble.Mode | { new?: boolean, refresh?: boolean } | string
---@return trouble.View?
function M.open(opts)
  opts = opts or {}
  local view, _opts = M._find_last(opts)
  if not view or _opts.new then
    if not _opts.mode then
      return Util.error("No mode specified")
    elseif not vim.tbl_contains(Config.modes(), _opts.mode) then
      return Util.error("Invalid mode `" .. _opts.mode .. "`")
    end
    view = View.new(_opts)
  end
  if view then
    if view:is_open() then
      if opts.refresh ~= false then
        view:refresh()
      end
    else
      view:open()
    end
    if _opts.focus ~= false then
      view:wait(function()
        if view.tab == vim.api.nvim_get_current_tabpage() then
          view.win:focus()
        end
      end)
    end
  end
  return view
end

-- Close the latest matching view in the current tab.
---@param opts? trouble.Mode|string
---@return trouble.View?
function M.close(opts)
  local view = M._find_last(opts)
  if view then
    view:close()
    return view
  end
end

-- Focus the most recently closed Trouble view in this tab and restore its cursor.
---@return trouble.View? view The saved view, or nil if this tab has no saved view.
function M.resume()
  return View.resume()
end

-- Toggle the given mode in the current tab.
---@param opts? trouble.Mode|string
---@return trouble.View?
function M.toggle(opts)
  if M.is_open(opts) then
    ---@diagnostic disable-next-line: return-type-mismatch
    return M.close(opts)
  else
    return M.open(opts)
  end
end

-- Return true for an open or opening view of this mode in the current tab.
---@param opts? trouble.Mode|string
function M.is_open(opts)
  return M._find_last(opts) ~= nil
end

-- Fetch fresh results for matching views in this tab, including results
-- removed with delete. This leaves the auto_refresh setting unchanged.
---@param opts? trouble.Mode|string
function M.refresh(opts)
  for _, view in ipairs(M._find(opts)) do
    view:refresh()
  end
end

-- Proxy to last view's action.
---@param action trouble.Action.spec
function M._action(action)
  return function(opts)
    opts = opts or {}
    if type(opts) == "string" then
      opts = { mode = opts }
    end
    opts = vim.tbl_deep_extend("force", {
      refresh = false,
    }, opts)
    local view = M.open(opts)
    if view then
      view:action(action, opts)
    end
    return view
  end
end

-- Return all filtered items in the latest matching view in this tab,
-- including items beyond max_items and excluding locally deleted results.
---@param opts? trouble.Mode|string
---@return trouble.Item[]
function M.get_items(opts)
  local view = M._find_last(opts)
  local ret = {} ---@type trouble.Item[]
  if view then
    for _, section in ipairs(view.sections) do
      vim.list_extend(ret, section.items)
    end
  end
  return ret
end

-- Renders a trouble list as a statusline component.
-- Check the docs for examples.
---@param opts? trouble.Mode|string|{hl_group?:string}
---@return {get: (fun():string), has: (fun():boolean)}
function M.statusline(opts)
  local Spec = require("trouble.spec")
  local Section = require("trouble.view.section")
  local Render = require("trouble.view.render")
  opts = Config.get(opts)
  opts.indent_guides = false
  opts.icons.indent.ws = ""
  local renderer = Render.new(opts, {
    multiline = false,
    indent = false,
  })
  local status = nil ---@type string?
  ---@cast opts trouble.Mode

  -- A statusline owns a section and renderer just like a results window. Keep
  -- its formatted string until the section reports new results.
  local section = Section.new(Spec.section(opts), opts)
  section.on_update = function()
    status = nil
    if package.loaded["lualine"] then
      vim.schedule(function()
        require("lualine").refresh()
      end)
    else
      vim.cmd.redrawstatus()
    end
  end
  section:listen()
  section:refresh()
  return {
    has = function()
      return section.node and section.node:count() > 0
    end,
    get = function()
      if status then
        return status
      end
      renderer:clear()
      renderer:sections({ section })
      status = renderer:statusline()
      if opts.hl_group then
        status = require("trouble.config.highlights").fix_statusline(status, opts.hl_group)
      end
      return status
    end,
  }
end

return setmetatable(M, {
  __index = function(_, k)
    if k == "last_mode" then
      return vim.t.trouble_last_mode
    end
    -- Keymaps and Lua callers share the named actions in config/actions.lua.
    return M._action(k)
  end,
})
