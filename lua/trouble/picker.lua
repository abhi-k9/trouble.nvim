-- Picker actions finish asynchronously. Their results must still belong to
-- the tab that sent them when an existing panel refreshes or a new one opens.
local api = vim.api
local M = {}

local tabs = {}
api.nvim_create_autocmd("TabClosed", {
  group = api.nvim_create_augroup("trouble.pickers", { clear = true }),
  callback = function()
    vim.schedule(function()
      for tab in pairs(tabs) do
        if not api.nvim_tabpage_is_valid(tab) then
          tabs[tab] = nil
        end
      end
    end)
  end,
})

---@param name string
function M.new(name)
  local function state()
    local tab = api.nvim_get_current_tabpage()
    tabs[tab] = tabs[tab] or {}
    tabs[tab][name] = tabs[tab][name] or { items = {} }
    return tabs[tab][name]
  end

  -- Keep the existing source.items API for integrations that seed a list.
  local source = setmetatable({}, {
    __index = function(_, key)
      if key == "items" then
        return state().items
      end
    end,
    __newindex = function(self, key, value)
      if key == "items" then
        state().items = value
      else
        rawset(self, key, value)
      end
    end,
  })

  ---@param cb trouble.Source.Callback
  function source.get(cb)
    cb(state().items)
  end

  function source.mode()
    for _, item in ipairs(state().items) do
      if item.text then
        return name
      end
    end
    return name .. "_files"
  end

  -- A newer selection supersedes an earlier scheduled open in the same tab.
  -- Closing the picker can itself switch tabs, so check ownership again.
  ---@param opts? trouble.Mode|string
  ---@param close? fun()
  function source.show(opts, close)
    local tab, current = api.nvim_get_current_tabpage(), state()
    local token = {}
    current.pending = token
    vim.schedule(function()
      if tab ~= api.nvim_get_current_tabpage() or current.pending ~= token then
        return
      end
      if close then
        close()
      end
      if tab == api.nvim_get_current_tabpage() and current.pending == token then
        current.pending = nil
        local options = type(opts) == "string" and { mode = opts } or opts or {}
        require("trouble").open(vim.tbl_extend("force", { mode = source.mode() }, options))
      end
    end)
  end

  return source
end

return M
