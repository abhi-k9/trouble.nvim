local Filter = require("trouble.filter")
local Main = require("trouble.view.main")
local Preview = require("trouble.view.preview")
local Promise = require("trouble.promise")
local Sort = require("trouble.sort")
local Sources = require("trouble.sources")
local Tree = require("trouble.tree")
local Util = require("trouble.util")

-- A section owns one source query and its current items and tree. Notify the
-- view through on_update so several sections can share one results window.
---@class trouble.Section
---@field section trouble.Section.opts
---@field source trouble.Source
---@field finder trouble.Source.get
---@field private _main? trouble.Main
---@field opts trouble.Config
---@field items trouble.Item[]
---@field node? trouble.Node
---@field private refresh_id number
---@field listener? table
---@field private cancel? fun()
---@field fetching boolean
---@field filter? trouble.Filter
---@field id number
---@field on_update? fun(self: trouble.Section)
---@field _refresh fun()
local M = {}
M._id = 0

---@param section trouble.Section.opts
---@param opts trouble.Config
function M.new(section, opts)
  local self = setmetatable({}, { __index = M })
  self.section = section
  self.opts = opts
  M._id = M._id + 1
  self.id = M._id
  self.finder, self.source = Sources.get(section.source)
  self.items = {}
  self.refresh_id = 0
  self:main()

  local _self = Util.weak(self)

  self._refresh = Util.throttle(
    function(section, listener)
      if section.listener == listener then
        return section:refresh()
      end
    end,
    Util.throttle_opts(opts.throttle.refresh, {
      ms = 20,
      is_running = function()
        local this = _self()
        return this and this.fetching
      end,
    })
  )

  return self
end

---@param opts? {update?: boolean, explicit?: boolean}
function M:refresh(opts)
  self.refresh_id = self.refresh_id + 1
  local refresh_id = self.refresh_id
  if self.cancel then
    self.cancel()
  end
  self.fetching = true
  return Promise.new(function(resolve)
    self.cancel = function()
      resolve(self)
    end
    self:main_call(function(main)
      local ctx = { opts = self.opts, main = main }
      -- A source can supply the final order when neither filter will reshape
      -- its results. Passing sorted=true in the callback skips the local sort.
      if not self.section.filter and not self.filter then
        ctx.sort = self.section.sort
      end
      self.finder(function(items, sorted)
        -- A source can reply after cancellation or timeout. Only the current
        -- request may replace the items and tree displayed by this section.
        if refresh_id ~= self.refresh_id then
          return resolve(self)
        end
        items = Filter.filter(items, self.section.filter, ctx)
        if self.filter then
          items = Filter.filter(items, self.filter, ctx)
        end
        if not sorted then
          items = Sort.sort(items, self.section.sort, ctx)
        end
        self.items = items
        self.node = Tree.build(items, self.section)
        if not (opts and opts.update == false) then
          self:update()
        end
        resolve(self)
      end, ctx)
    end)
  end)
    :catch(Util.error)
    :timeout(2000)
    :catch(function() end)
    :finally(function()
      if refresh_id == self.refresh_id then
        self.cancel = nil
        self.refresh_id = self.refresh_id + 1
        self.fetching = false
      end
    end)
end

---@param fn fun(main: trouble.Main)
function M:main_call(fn)
  local main = self:main()

  if not main then
    return
  end

  if Preview.is_win(main.win) then
    return
  end

  -- Sources can use buffer 0, the cursor and the window-local location list.
  -- Run the getter in the editor context captured for this section.
  local current = {
    win = vim.api.nvim_get_current_win(),
    buf = vim.api.nvim_get_current_buf(),
    cursor = vim.api.nvim_win_get_cursor(0),
  }

  if vim.deep_equal(current, main) then
    fn(main)
  elseif vim.api.nvim_win_get_buf(main.win) == main.buf then
    vim.api.nvim_win_call(main.win, function()
      fn(main)
    end)
  else
    Util.debug({
      "Main window switched buffers",
      "Main: " .. vim.api.nvim_buf_get_name(main.buf),
      "Current: " .. vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(main.win)),
    })
  end
end

function M:update()
  if self.on_update then
    self:on_update()
  end
end

function M:main()
  self._main = Main.get(self.opts.pinned and self._main or nil)
  return self._main
end

function M:augroup()
  return "trouble.section." .. self.section.source .. "." .. self.id
end

function M:cancel_refresh()
  self.refresh_id = self.refresh_id + 1
  self.fetching = false
  if self.cancel then
    self.cancel()
    self.cancel = nil
  end
end

function M:stop()
  self.listener = nil
  self:cancel_refresh()
  pcall(vim.api.nvim_del_augroup_by_name, self:augroup())
end

function M:listen()
  -- Queued refreshes capture this table. Replacing it gives each listener a
  -- distinct identity so callbacks from an earlier mount can be discarded.
  self.listener = {}
  local _self = Util.weak(self)

  local group = vim.api.nvim_create_augroup(self:augroup(), { clear = true })
  for _, event in ipairs(self.section.events or {}) do
    vim.api.nvim_create_autocmd(event.event, {
      group = group,
      pattern = event.pattern,
      callback = function(e)
        local this = _self()
        if not this then
          return true
        end
        if not this.opts.auto_refresh then
          return
        end
        if not vim.api.nvim_buf_is_valid(e.buf) then
          return
        end
        if event.main then
          local main = this:main()
          if main and main.buf ~= e.buf then
            return
          end
        end
        if e.event == "BufEnter" and vim.bo[e.buf].buftype ~= "" then
          return
        end
        this:_refresh(this.listener)
      end,
    })
  end
end

return M
