local Format = require("trouble.format")
local Main = require("trouble.view.main")
local Path = require("trouble.path")
local Preview = require("trouble.view.preview")
local Promise = require("trouble.promise")
local Render = require("trouble.view.render")
local Section = require("trouble.view.section")
local Spec = require("trouble.spec")
local Text = require("trouble.view.text")
local Util = require("trouble.util")
local Window = require("trouble.view.window")

---@class trouble.View
---@field tab number
---@field win trouble.Window
---@field preview_win? trouble.Window
---@field private cancel_preview? fun()
---@field opts trouble.Mode
---@field sections trouble.Section[]
---@field renderer trouble.Render
---@field first_render trouble.Promise
---@field first_update trouble.Promise
---@field hidden? boolean
---@field private opening_win? number
---@field private pending_update? boolean
---@field moving_until number
---@field clicked_until number
---@field state table<string,any>
---@field _filters table<string, trouble.ViewFilter>
---@field private _main? trouble.Main
local M = {}
M.__index = M
local _idx = 0
-- Creation order lets the API find the newest matching view. Weak keys allow
-- discarded views to be collected once their window and callbacks release them.
---@type table<trouble.View, number>
M._views = setmetatable({}, { __mode = "k" })

-- Keep strongly referenced auto-open views, saved cursor locations and
-- resume history only for the lifetime of the tab that owns them.
---@class trouble.Tab
---@field auto trouble.View[]
---@field last table<string, trouble.Render.Location>
---@field hidden? {view:trouble.View, position:table}
local tabs = {} ---@type table<number, trouble.Tab>
local tab_group = vim.api.nvim_create_augroup("trouble.tabs", { clear = true })
vim.api.nvim_create_autocmd("TabClosed", {
  group = tab_group,
  callback = function()
    vim.schedule(function()
      for tab in pairs(tabs) do
        if not vim.api.nvim_tabpage_is_valid(tab) then
          for _, view in ipairs(tabs[tab].auto) do
            for _, section in ipairs(view.sections) do
              section:stop()
            end
          end
          tabs[tab] = nil
        end
      end
    end)
  end,
})

-- A background tab can miss an event (e.g. updated diagnostics) or finish
-- a refresh. Only fetch again for missed events. Otherwise redraw the result.
vim.api.nvim_create_autocmd("TabEnter", {
  group = tab_group,
  callback = function()
    for _, entry in ipairs(M.get()) do
      local view = entry.view
      for _, section in ipairs(view.sections) do
        if section.dirty and section.listener and section.opts.auto_refresh then
          section:_refresh(section.listener)
        end
      end
      if view.pending_update then
        view:update()
      end
    end
  end,
})

M.MOVING_DELAY = 4000

local uv = vim.uv

-- Setup runs on the next tick and on TabEnter. They can target the same
-- tab if the user switches immediately. A hidden panel still owns its mode.
---@param mode string
function M.setup_auto(mode)
  local tab = tabs[vim.api.nvim_get_current_tabpage()]
  for _, view in ipairs(tab and tab.auto or {}) do
    if view.opts.mode == mode then
      return
    end
  end
  M.new(require("trouble.config").get(mode))
end

---@param opts trouble.Mode
function M.new(opts)
  local self = setmetatable({}, M)
  self.tab = vim.api.nvim_get_current_tabpage()
  tabs[self.tab] = tabs[self.tab] or { auto = {}, last = {} }
  _idx = _idx + 1
  M._views[self] = _idx
  self.state = {}
  self.opts = opts or {}
  self._filters = {}
  self.first_render = Promise.new(function() end)
  self.first_update = Promise.new(function() end)
  self.opts.win = vim.tbl_deep_extend("force", self.opts.win or {}, Window.FOLDS)
  self.opts.win.on_mount = function()
    self:on_mount()
  end
  self.opts.win.on_close = function()
    -- Resume and auto-open can mount this view again without calling open().
    self.first_render = Promise.new(function() end)
    self:close_preview()
    if self.win:valid() and tabs[self.tab] then
      local win = self.win.win
      tabs[self.tab].hidden = {
        view = self,
        position = vim.api.nvim_win_call(win, vim.fn.winsaveview),
      }
    end
    for _, section in ipairs(self.sections) do
      if self.hidden or not self.opts.auto_open then
        section:stop()
      else
        section:cancel_refresh()
      end
    end
  end

  self.sections = {}
  for _, s in ipairs(Spec.sections(self.opts)) do
    local section = Section.new(s, self.opts, self.tab)
    section.on_update = function()
      self:update()
    end
    table.insert(self.sections, section)
  end

  self.win = Window.new(self.opts.win)
  self.opts.win = self.win.opts

  self.preview_win = Window.new(self.opts.preview)

  self.renderer = Render.new(self.opts, {
    padding = vim.tbl_get(self.opts.win, "padding", "left") or 0,
    multiline = self.opts.multiline,
  })
  self.update = Util.throttle(M.update, Util.throttle_opts(self.opts.throttle.update, { ms = 10 }))
  self.render = Util.throttle(M.render, Util.throttle_opts(self.opts.throttle.render, { ms = 10 }))
  self.follow = Util.throttle(M.follow, Util.throttle_opts(self.opts.throttle.follow, { ms = 100 }))

  if self.opts.auto_open then
    table.insert(tabs[self.tab].auto, self)
    self:listen()
    self:refresh()
  end
  self.moving_until = 0
  self.clicked_until = 0
  return self
end

---@alias trouble.View.filter {debug?: boolean, open?:boolean, mode?: string}

---@param filter? trouble.View.filter
function M.get(filter)
  filter = filter or {}
  local tab = vim.api.nvim_get_current_tabpage()
  ---@type {idx:number, mode?: string, view: trouble.View, is_open: boolean}[]
  local ret = {}
  for view, idx in pairs(M._views) do
    local is_open = view.win:valid()
    local opening = view.opening_win and vim.api.nvim_win_is_valid(view.opening_win)
    local ok = view.tab == tab and (is_open or (view.opts.auto_open and not view.hidden) or opening)
    ok = ok and (not filter.mode or filter.mode == view.opts.mode)
    ok = ok and (not filter.open or is_open or opening)
    if ok then
      ret[#ret + 1] = {
        idx = idx,
        mode = view.opts.mode,
        view = not filter.debug and view or {},
        is_open = is_open,
      }
    end
  end
  table.sort(ret, function(a, b)
    return a.idx < b.idx
  end)
  return ret
end

function M:on_mount()
  vim.w[self.win.win].trouble = {
    mode = self.opts.mode,
    type = self.opts.win.type,
    relative = self.opts.win.relative,
    position = self.opts.win.position,
  }

  self:listen()
  self.win:on("WinLeave", function()
    if self.opts.preview.type == "main" and uv.now() < self.clicked_until and Preview.is_open(self) then
      local main = self.preview_win.opts.win
      local preview = self.preview_win.win
      if main and preview and vim.api.nvim_win_is_valid(main) and vim.api.nvim_win_is_valid(preview) then
        local view = vim.api.nvim_win_call(preview, vim.fn.winsaveview)
        vim.api.nvim_win_call(main, function()
          vim.fn.winrestview(view)
        end)
        vim.api.nvim_set_current_win(main)
      end
    end
    self:close_preview()
  end)

  local _self = Util.weak(self)

  -- A render, cursor movement or focus change can replace the target while
  -- the debounce timer waits. Only preview the still-selected result.
  local preview
  preview, self.cancel_preview = Util.throttle(
    function(view, item)
      if view.opts.auto_preview and vim.api.nvim_get_current_win() == view.win.win and view:at().item == item then
        view:preview(item)
      end
    end,
    Util.throttle_opts(self.opts.throttle.preview, {
      ms = 100,
      debounce = true,
    })
  )

  self.win:on("CursorMoved", function()
    local this = _self()
    if not this then
      return true
    end
    local loc = this:at()
    tabs[this.tab].last[this.opts.mode or ""] = loc
    if this.opts.auto_preview and loc.item then
      preview(this, loc.item)
    elseif this.opts.auto_preview then
      this:close_preview()
    end
  end)

  if self.opts.follow then
    -- tracking of the current item
    self.win:on("CursorMoved", function()
      local this = _self()
      if not this then
        return true
      end
      if this.win:valid() then
        this:follow()
      end
    end, { buffer = false })
  end

  self.win:on("OptionSet", function()
    local this = _self()
    if not this then
      return true
    end
    if this.win:valid() then
      local foldlevel = vim.wo[this.win.win].foldlevel
      if foldlevel ~= this.renderer.foldlevel then
        this:fold_level({ level = foldlevel })
      end
    end
  end, { pattern = "foldlevel", buffer = false })

  for k, v in pairs(self.opts.keys) do
    if v ~= false then
      self:map(k, v)
    end
  end

  self.win:map("<leftmouse>", function()
    self.clicked_until = uv.now() + 100
    return "<leftmouse>"
  end, { remap = false, expr = true })
end

---@param node? trouble.Node
function M:delete(node)
  local selection = node and { node } or self:selection()
  if #selection == 0 then
    return
  end
  self:close_preview()
  self.opts.auto_refresh = false
  local selected = {}
  for _, n in ipairs(selection) do
    selected[n] = true
  end
  for _, section in ipairs(self.sections) do
    section:delete(selected)
  end
  self:update()
end

---@param node? trouble.Node
---@param opts? trouble.Render.fold_opts
function M:fold(node, opts)
  node = node or self:at().node
  if node then
    self.renderer:fold(node, opts)
    self:render()
  end
end

---@param opts {level?:number, add?:number}
function M:fold_level(opts)
  self.renderer:fold_level(opts)
  self:render()
end

---@param item? trouble.Item
---@param opts? {split?: boolean, vsplit?:boolean}
function M:jump(item, opts)
  opts = opts or {}
  item = item or self:at().item
  if not item then
    return Util.warn("No item to jump to")
  end
  local buf, err = Path.load(item)
  if not buf then
    return Util.warn(err)
  end
  local pos = item.pos
  if item.source == "qf" and item.item.lnum then
    pos = require("trouble.sources.qf").positions(item.item, buf)
    if not pos then
      return Util.warn("Quickfix pattern no longer matches " .. item.filename)
    end
  end
  -- Results can outlive their target line. Validate before splitting the
  -- editor so a failed jump leaves the user's layout intact.
  if pos[1] > vim.api.nvim_buf_line_count(item.buf) then
    Util.warn(("Line %d is outside %s"):format(pos[1], item.filename))
    return
  end
  if not vim.bo[item.buf].buflisted then
    vim.bo[item.buf].buflisted = true
  end
  local main = self:main()
  local win = main and main.win or 0
  local original = vim.api.nvim_get_current_win()
  local split
  -- A fixed editor or a failing BufEnter handler may reject the switch even
  -- after the file loaded. Roll back only the split created by this jump.
  local ok, failure = pcall(function()
    vim.api.nvim_win_call(win, function()
      vim.cmd("normal! m'")
      if opts.split or opts.vsplit then
        vim.cmd(opts.split and "split" or "vsplit")
        split = vim.api.nvim_get_current_win()
      end
    end)
    win = split or win
    vim.api.nvim_win_set_buf(win, buf)
    -- Focus before positioning the cursor for splitkeep=screen.
    vim.api.nvim_set_current_win(win)
    vim.api.nvim_win_set_cursor(win, pos)
    vim.api.nvim_win_call(win, function()
      vim.cmd("norm! zzzv")
    end)
  end)
  if not ok then
    if split and vim.api.nvim_win_is_valid(split) then
      pcall(vim.api.nvim_win_close, split, false)
    end
    if vim.api.nvim_win_is_valid(original) then
      vim.api.nvim_set_current_win(original)
    end
    return Util.warn(tostring(failure))
  end
  vim.schedule(function()
    self:close_preview()
  end)
  return item
end

function M:wait(fn)
  -- Even a fulfilled promise defers its callback. A close or a new open
  -- replaces the promise, so a late action cannot target another mount.
  local render = self.first_render
  render:next(function()
    if self.first_render == render and self.win:valid() and self.tab == vim.api.nvim_get_current_tabpage() then
      fn()
    end
  end)
end

---@param item? trouble.Item
function M:preview(item)
  item = item or self:at().item
  if not item then
    return Util.warn("No item to preview")
  end

  return Preview.open(self, item, { scratch = self.opts.preview.scratch })
end

-- Invalidate both delayed work and the visible preview owned by this view.
function M:close_preview()
  if self.cancel_preview then
    self.cancel_preview()
  end
  Preview.close(self)
end

function M:main()
  self._main = Main.get(self.opts.pinned and self._main or nil)
  return self._main
end

function M:goto_main()
  local main = self:main()
  if main then
    vim.api.nvim_set_current_win(main.win)
  end
end

function M:listen()
  self:main()

  for _, section in ipairs(self.sections) do
    section:listen()
  end
end

---@param cursor? number[]
function M:at(cursor)
  if not self.win.buf or not vim.api.nvim_buf_is_valid(self.win.buf) or (not cursor and not self.win:valid()) then
    return {}
  end
  cursor = cursor or vim.api.nvim_win_get_cursor(self.win.win)
  return self.renderer:at(cursor[1])
end

function M:selection()
  if not vim.fn.mode():lower():find("v") then
    local ret = self:at()
    return ret.node and { ret.node } or {}
  end
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<esc>", true, false, true), "x", false)

  local from = vim.api.nvim_buf_get_mark(self.win.buf, "<")[1]
  local to = vim.api.nvim_buf_get_mark(self.win.buf, ">")[1]
  ---@type trouble.Node[]
  local ret = {}
  local seen = {}
  for row = from, to do
    local node = self.renderer:at(row).node
    if node and not seen[node] then
      seen[node] = true
      ret[#ret + 1] = node
    end
  end
  return ret
end

---@param key string
---@param action trouble.Action.spec
function M:map(key, action)
  action = Spec.action(action)
  local _self = Util.weak(self)
  self.win:map(key, function()
    local this = _self()
    if this then
      this:action(action)
    end
  end, { desc = action.desc, mode = action.mode })
end

-- A directory or severity heading can also carry a representative item.
-- Only filename groups identify a file, including when its rows are folded.
---@param loc trouble.Render.Location
local function file_heading(loc)
  local group = loc.node and loc.node.group
  if group and group.fields and vim.tbl_contains(group.fields, "filename") then
    return loc.node.item
  end
end

---@param opts? {idx?: number, up?:number, down?:number, jump?:boolean, by_file?:boolean}
function M:move(opts)
  -- Suppress follow until the last movement has settled.
  self.moving_until = uv.now() + M.MOVING_DELAY

  opts = opts or {}
  local cursor = vim.api.nvim_win_get_cursor(self.win.win)
  local from, step = 1, 1
  local to = vim.api.nvim_buf_line_count(self.win.buf)
  local todo = opts.idx or opts.up or opts.down or 0

  if opts.idx and opts.idx < 0 then
    from, to, step = to, 1, -1
    todo = math.abs(todo)
  elseif opts.down then
    from = cursor[1] + 1
  elseif opts.up then
    from, to, step = cursor[1] - 1, 1, -1
  end

  local file
  if opts.by_file then
    local loc = self:at(cursor)
    local current = loc.item or file_heading(loc)
    file = current and Path.key(current)
  end

  -- At either end the scan must stay empty, never turn back onto this row.
  for row = from, to, step do
    local info = self.renderer:at(row)
    local item = info.item
    if opts.by_file then
      item = file_heading(info)
      if item and info.first_line then
        local key = Path.key(item)
        item = key ~= file and item or nil
        file = key
      end
    end
    if item and info.first_line then
      todo = todo - 1
      if todo == 0 then
        vim.api.nvim_win_set_cursor(self.win.win, { row, cursor[2] })
        if opts.jump then
          self:jump(item)
        end
        break
      end
    end
  end
end

---@param action trouble.Action.spec
---@param opts? table
---@param count1? integer Count captured by the API before opening the view.
function M:action(action, opts, count1)
  -- Neovim can reset v:count1 while we wait. Resolve the row later so
  -- consecutive commands each start where the previous one finished.
  count1 = count1 or vim.v.count1
  action = Spec.action(action)
  self:wait(function()
    local at = self:at()
    action.action(self, {
      count1 = count1,
      item = at.item,
      node = at.node,
      opts = type(opts) == "table" and opts or {},
    })
  end)
end

---@param opts? {update?: boolean, opening?: boolean, explicit?: boolean}
function M:refresh(opts)
  opts = opts or {}
  if not (opts.opening or self.win:valid() or self.opts.auto_open) then
    return
  end
  if not opts.opening and opts.explicit ~= false then
    self:request()
  end
  ---@param section trouble.Section
  return Promise.all(vim.tbl_map(function(section)
    return section:refresh(opts)
  end, self.sections))
end

function M:request()
  for _, section in ipairs(self.sections) do
    if section.source.request_refresh then
      section:main_call(section.source.request_refresh)
    end
  end
end

function M:help()
  local text = Text.new({ padding = 1 })

  text:nl():append("# Help ", "Title"):nl()
  text:append("Press ", "Comment"):append("<q>", "Special"):append(" to close", "Comment"):nl():nl()
  text:append("# Keymaps ", "Title"):nl():nl()
  ---@type string[]
  local keys = vim.tbl_keys(self.win.keys)
  table.sort(keys, function(a, b)
    local lowa = string.lower(a)
    local lowb = string.lower(b)
    if lowa == lowb then
      return a > b -- Preserve original order for equal strings
    else
      return lowa < lowb
    end
  end)
  for _, key in ipairs(keys) do
    local desc = self.win.keys[key]
    text:append("  - ", "@punctuation.special.markdown")
    text:append(key, "Special"):append(" "):append(desc):nl()
  end
  text:trim()

  local win = Window.new({
    type = "float",
    size = { width = text:width(), height = text:height() },
    border = "rounded",
    wo = { cursorline = false },
  })
  win:open():focus()
  text:render(win.buf)
  vim.bo[win.buf].modifiable = false

  win:map("<esc>", win.close)
  win:map("q", win.close)
end

function M:is_open()
  return self.win:valid()
end

function M:open()
  if self.win:valid() or (self.opening_win and vim.api.nvim_win_is_valid(self.opening_win)) then
    return self
  end
  local source = self:main().win
  -- Record the originating window while sources reply. A second open can
  -- reuse this view, and close can invalidate the pending open before it mounts.
  self.opening_win = source
  self.first_render = Promise.new(function() end)
  local opening = Promise.new(function() end)
  self.first_update = opening
  self
    :refresh({ update = false, opening = true })
    :next(function()
      if self.first_update ~= opening or self.opening_win ~= source then
        return
      end
      self.opening_win = nil
      -- A slow source must never mount or jump in a different tab.
      if not vim.api.nvim_win_is_valid(source) or self.tab ~= vim.api.nvim_get_current_tabpage() then
        return
      end
      local count = self:count()
      if count == 0 then
        if not self.opts.open_no_results then
          if self.opts.warn_no_results then
            Util.warn({
              "No results for **" .. self.opts.mode .. "**",
              "Buffer: " .. vim.api.nvim_buf_get_name(self:main().buf),
            })
          end
          return
        end
      elseif self.opts.auto_jump and self:count(true) == 1 and self:jump(self:flatten()[1]) then
        return self:close()
      end
      self.win:open()
      self:request()
      self:update()
    end)
    :next(opening.resolve)
  return self
end

function M.resume()
  local tab = tabs[vim.api.nvim_get_current_tabpage()]
  local saved = tab and tab.hidden
  if not saved then
    return Util.info("No Trouble view to resume in this tab")
  end
  local view = saved.view
  view.hidden = false
  if not view:is_open() then
    -- Reuse the saved sections and folds. A normal view:open() would fetch
    -- the source again, which may now point to a different quickfix list.
    view.win:open()
    M.render(view)
    vim.api.nvim_win_call(view.win.win, function()
      vim.fn.winrestview(saved.position)
    end)
  end
  view.win:focus()
  return view
end

function M:hide()
  self.hidden = true
  return self:close()
end

function M:close()
  if self.opening_win then
    for _, section in ipairs(self.sections) do
      section:stop()
    end
  end
  self.opening_win = nil
  if vim.api.nvim_get_current_win() == self.win.win then
    self:goto_main()
  end
  self:close_preview()
  self.win:close()
  return self
end

---@param all? boolean Include filtered items beyond the display limit for auto_jump.
function M:count(all)
  local count = 0
  for _, section in ipairs(self.sections) do
    if all then
      count = count + #section.items
    elseif section.node then
      count = count + section.node:count()
    end
  end
  return count
end

function M:flatten()
  local ret = {}
  for _, section in ipairs(self.sections) do
    if section.node then
      section.node:flatten(ret)
    end
  end
  return ret
end

-- Sections call update after fetching. Decide whether the result count should
-- open or close the panel before asking the renderer to rebuild its rows.
function M:update()
  if self.tab ~= vim.api.nvim_get_current_tabpage() then
    self.pending_update = true
    return
  end
  self.pending_update = false
  local is_open = self.win:valid()
  local count = self:count()

  if count == 0 and is_open and self.opts.auto_close then
    return self:close()
  end

  if self.opts.auto_open and not self.hidden and not is_open and count > 0 then
    self.win:open()
    is_open = true
  end

  if not is_open then
    return
  end

  self:render()
end

---@param filter trouble.Filter
---@param opts? trouble.ViewFilter.opts
function M:filter(filter, opts)
  opts = opts or {}

  ---@type trouble.ViewFilter
  local view_filter = vim.tbl_deep_extend("force", {
    id = vim.inspect(filter),
    filter = filter,
    data = opts.data,
    template = opts.template,
  }, opts)

  if opts.del or (opts.toggle and self._filters[view_filter.id]) then
    self._filters[view_filter.id] = nil
  else
    self._filters[view_filter.id] = view_filter
  end

  local filters = vim.tbl_count(self._filters) > 0
      and vim.tbl_map(function(f)
        return f.filter
      end, vim.tbl_values(self._filters))
    or nil

  for _, section in ipairs(self.sections) do
    section.filter = filters
  end
  self:refresh({ explicit = false })
end

function M:header()
  local ret = {} ---@type trouble.Format[][]
  for _, filter in pairs(self._filters) do
    local data = vim.tbl_deep_extend("force", {
      filter = filter.filter,
    }, type(filter.filter) == "table" and filter.filter or {}, filter.data or {})
    local template = filter.template or "{hl:Title}Filter:{hl} {filter}"
    ret[#ret + 1] = self:format(template, data)
  end
  return ret
end

---@param id string
function M:get_filter(id)
  return self._filters[id]
end

---@param template string
---@param data table<string,any>
function M:format(template, data)
  data.source = "view"
  assert(self.opts, "opts is nil")
  return Format.format(template, { item = data, opts = self.opts })
end

-- Capture the old row's node before rebuilding the row map. Sorting, grouping
-- or folding can move that node to a different row on this render.
function M:render()
  if not self.win:valid() then
    return
  end

  local loc = self:at()
  local restore_loc = self.opts.restore and self.first_render:is_pending() and tabs[self.tab].last[self.opts.mode or ""]
  if restore_loc then
    loc = restore_loc
  end

  -- render sections
  self.renderer:clear()
  self.renderer:nl()
  for _ = 1, vim.tbl_get(self.opts.win, "padding", "top") or 0 do
    self.renderer:nl()
  end

  local header = self:header()
  for _, h in ipairs(header) do
    for _, ff in ipairs(h) do
      self.renderer:append(ff.text, ff)
    end
    self.renderer:nl()
  end

  self.renderer:sections(self.sections)
  self.renderer:trim()

  -- calculate initial folds
  if self.renderer.foldlevel == nil then
    local level = vim.wo[self.win.win].foldlevel
    if level < self.renderer.max_depth then
      self.renderer:fold_level({ level = level })
      -- render again to apply folds
      return self:render()
    end
  end

  vim.schedule(self.first_render.resolve)

  -- render extmarks and restore window view
  local view = vim.api.nvim_win_call(self.win.win, vim.fn.winsaveview)
  self.renderer:render(self.win.buf)
  vim.api.nvim_win_call(self.win.win, function()
    vim.fn.winrestview(view)
  end)

  if self.opts.follow then
    -- Following is throttled. Restore the cursor now and let the scheduled
    -- follow adjust it if the main window has a matching position.
    self:follow()
  end

  -- when window is at top, dont move cursor
  if not restore_loc and view.topline == 1 then
    return
  end

  -- fast exit when cursor is already on the right item
  local new_loc = self:at()
  if new_loc.node and loc.node and new_loc.node.id == loc.node.id then
    return
  end

  -- Move cursor to the same item
  local cursor = vim.api.nvim_win_get_cursor(self.win.win)
  local item_row ---@type number?
  if loc.node then
    for row, l in pairs(self.renderer._locations) do
      if loc.node:is(l.node) then
        item_row = row
        break
      end
    end
  end

  -- Move cursor to the actual item when found
  if item_row and item_row ~= cursor[1] then
    vim.api.nvim_win_set_cursor(self.win.win, { item_row, cursor[2] })
    return
  end
end

-- When not in the trouble window, try to show the range
function M:follow()
  if not self.win:valid() or self.tab ~= vim.api.nvim_get_current_tabpage() then
    return
  end
  if uv.now() < self.moving_until then -- dont follow when moving
    return
  end
  local current_win = vim.api.nvim_get_current_win()
  if current_win == self.win.win then -- inside the trouble window
    return
  end
  local Filter = require("trouble.filter")
  local ctx = { opts = self.opts, main = self:main() }
  local fname = ctx.main.filename
  local loc = self:at()

  -- check if we're already in the file group
  local in_group = loc.node and loc.node.item and Path.key(loc.node.item) == fname

  ---@type number[]|nil
  local cursor_item = nil
  local cursor_group = cursor_item

  for row, l in pairs(self.renderer._locations) do
    -- only return the group if we're not yet in the group
    -- and the group's filename matches the current file
    local is_group = not in_group and l.node and l.node.group and l.node.item and Path.key(l.node.item) == fname
    if is_group then
      cursor_group = { row, 1 }
    end

    -- prefer a full match
    local is_current = l.item and Filter.is(l.item, { range = true }, ctx)
    if is_current then
      cursor_item = { row, 1 }
    end
  end

  local cursor = cursor_item or cursor_group
  if cursor then
    -- make sure the cursorline is visible
    vim.wo[self.win.win].cursorline = true
    vim.api.nvim_win_set_cursor(self.win.win, cursor)
    return true
  end
end

return M
