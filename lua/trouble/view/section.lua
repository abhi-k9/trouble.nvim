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
---@field tab? number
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
---@field dirty? boolean An event arrived while another tab was active.
---@field filter? trouble.Filter
---@field id number
---@field on_update? fun(self: trouble.Section)
---@field _refresh fun()
---@field private cancel_pending fun()
local M = {}
M._id = 0

---@param section trouble.Section.opts
---@param opts trouble.Config
---@param tab? number Window sections belong to a tab. Statuslines follow the active tab.
function M.new(section, opts, tab)
  local self = setmetatable({}, { __index = M })
  self.tab = tab
  self.section = section
  self.opts = opts
  M._id = M._id + 1
  self.id = M._id
  self.finder, self.source = Sources.get(section.source)
  self.items = {}
  self.refresh_id = 0
  self:main()

  local _self = Util.weak(self)

  self._refresh, self.cancel_pending = Util.throttle(
    function(current, listener)
      if current.listener == listener then
        if current:active() then
          return current:refresh()
        end
        current.dirty = true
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

-- Build the new tree before replacing either half of the published snapshot.
---@private
---@param items trouble.Item[]
---@param sorted? boolean
---@param ctx trouble.Source.ctx
---@param opts? {update?:boolean}
function M:apply(items, sorted, ctx, opts)
  items = Filter.filter(items, self.section.filter, ctx)
  if self.filter then
    items = Filter.filter(items, self.filter, ctx)
  end
  if not sorted then
    items = Sort.sort(items, self.section.sort, ctx)
  end
  self.node = Tree.build(items, self.section)
  self.items = items
  if not (opts and opts.update == false) then
    self:update()
  end
end

---@param opts? {update?: boolean}
function M:refresh(opts)
  self:cancel_refresh()
  self.dirty = false
  local refresh_id = self.refresh_id
  local function is_current()
    return refresh_id == self.refresh_id
  end
  self.fetching = true
  return Promise.new(function(resolve, reject)
    self.cancel = function()
      resolve(self)
    end
    local started = self:main_call(function(main)
      local ctx = { opts = self.opts, main = main, is_current = is_current }
      -- A source can supply the final order when neither filter will reshape
      -- its results. Passing sorted=true in the callback skips the local sort.
      if not self.section.filter and not self.filter then
        ctx.sort = self.section.sort
      end
      local received = false
      self.finder(function(items, sorted)
        -- A synchronous source can reply again before finally runs. An
        -- asynchronous one can fail outside the promise executor.
        if received or not is_current() then
          return
        end
        received = true
        local ok, err = pcall(self.apply, self, items, sorted, ctx, opts)
        if not ok then
          return reject(err)
        end
        resolve(self)
      end, ctx)
    end)
    if not started then
      resolve(self)
    end
  end)
    :catch(Util.error)
    :timeout(2000)
    :catch(function() end)
    :finally(function()
      if is_current() then
        self.cancel = nil
        self.refresh_id = self.refresh_id + 1
        self.fetching = false
      end
    end)
end

---@param fn fun(main: trouble.Main)
---@return boolean called
function M:main_call(fn)
  local main = self:main()
  if not main or Preview.is_win(main.win) then
    return false
  end

  -- Sources can use buffer 0, the cursor and the window-local location list.
  -- Run the getter in the editor context captured for this section.
  if vim.api.nvim_win_get_buf(main.win) == main.buf then
    vim.api.nvim_win_call(main.win, function()
      fn(main)
    end)
    return true
  else
    Util.debug({
      "Main window switched buffers",
      "Main: " .. vim.api.nvim_buf_get_name(main.buf),
      "Current: " .. vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(main.win)),
    })
    return false
  end
end

-- Deletion edits the section's snapshot. Never mutate a source's shared
-- list. Rebuild once to refresh all ancestor counts and fill display slots
-- from any filtered items beyond max_items.
---@param selected table<trouble.Node, boolean>
function M:delete(selected)
  self:cancel_refresh()
  if not self.node then
    return
  end
  local removed = {}
  self.node:collect_selected(selected, removed)
  if next(removed) then
    self.items = vim.tbl_filter(function(item)
      return not removed[item]
    end, self.items)
    self.node = Tree.build(self.items, self.section)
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
  self.cancel_pending()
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

function M:active()
  return not self.tab or self.tab == vim.api.nvim_get_current_tabpage()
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
        if not this:active() then
          this.dirty = true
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
