local Format = require("trouble.format")
local Indent = require("trouble.view.indent")
local Text = require("trouble.view.text")
local Util = require("trouble.util")

---@alias trouble.Render.Location {item?: trouble.Item, node?: trouble.Node, first_line?:boolean}
---@class trouble.Render: trouble.Text
---@field _locations trouble.Render.Location[] Maps line numbers to items.
---@field _folded table<string, true>
---@field private _segments table<trouble.Item, table<string, TextSegment[]>>
---@field root_nodes trouble.Node[]
---@field foldlevel? number
---@field foldenable boolean
---@field max_depth number
---@field opts trouble.Config
local M = setmetatable({}, Text)
M.__index = M

---@param text_opts trouble.Text.opts
---@param opts trouble.Config
function M.new(opts, text_opts)
  local text = Text.new(text_opts)
  ---@type trouble.Render
  ---@diagnostic disable-next-line: assign-type-mismatch
  local self = setmetatable(text, M)
  self.opts = opts
  -- Sources share items across panels and statuslines. Keep formatting
  -- private to this renderer and release items when their source drops them.
  self._segments = setmetatable({}, { __mode = "k" })
  -- Redraws rebuild the node objects. Remember folds by ID so a refreshed
  -- group can recover its state when clear() discards the previous row map.
  self._folded = {}
  self.foldenable = true
  self:clear()
  return self
end

---@alias trouble.Render.fold_opts {action?: "open"|"close"|"toggle", recursive?: boolean}
---@param node trouble.Node
---@param opts? trouble.Render.fold_opts
function M:fold(node, opts)
  self.foldenable = true
  opts = opts or {}
  local action = opts.action or "toggle"
  if node:is_leaf() and node.parent then
    node = node.parent
  end
  local id = node.id
  if action == "toggle" then
    if self._folded[id] then
      action = "open"
    else
      action = "close"
    end
  end
  local stack = { node }
  while #stack > 0 do
    local n = table.remove(stack) --[[@as trouble.Node]]
    if not n:is_leaf() then
      if action == "open" then
        self._folded[n.id] = nil
        local parent = n.parent
        while parent do
          self._folded[parent.id] = nil
          parent = parent.parent
        end
      else
        self._folded[n.id] = true
      end
      if opts.recursive then
        for _, c in ipairs(n.children or {}) do
          table.insert(stack, c)
        end
      end
    end
  end
end

---@param opts {level?:number, add?:number}
function M:fold_level(opts)
  self.foldenable = true
  self.foldlevel = self.foldlevel or (self.max_depth - 1)
  if opts.level then
    self.foldlevel = opts.level
  end
  if opts.add then
    self.foldlevel = self.foldlevel + opts.add
  end
  self.foldlevel = math.min(self.max_depth - 1, self.foldlevel)
  self.foldlevel = math.max(0, self.foldlevel)
  local stack = {}
  for _, node in ipairs(self.root_nodes) do
    table.insert(stack, node)
  end
  while #stack > 0 do
    ---@type trouble.Node
    local node = table.remove(stack)
    if not node:is_leaf() then
      if node:depth() > self.foldlevel then
        self._folded[node.id] = true
      else
        self._folded[node.id] = nil
      end
      for _, c in ipairs(node.children or {}) do
        table.insert(stack, c)
      end
    end
  end
end

function M:clear()
  self.max_depth = 0
  self._lines = {}
  self._locations = {}
  self.root_nodes = {}
end

---@param sections trouble.Section[]
function M:sections(sections)
  for _, section in ipairs(sections) do
    local nodes = section.node and section.node.children
    if nodes and #nodes > 0 then
      self:section(section.section, nodes)
    end
  end
end

---@param section trouble.Section.opts
---@param nodes trouble.Node[]
function M:section(section, nodes)
  for n, node in ipairs(nodes) do
    table.insert(self.root_nodes, node)
    self.max_depth = math.max(self.max_depth, node:degree())
    self:node(node, section, Indent.new(self.opts.icons.indent), n == #nodes)
  end
end

function M:is_folded(node)
  return self.foldenable and self._folded[node.id]
end

---@param node trouble.Node
---@param section trouble.Section.opts
---@param indent trouble.Indent
---@param is_last boolean
function M:node(node, section, indent, is_last)
  node.folded = self:is_folded(node)
  if node.item then
    ---@type trouble.Indent.type
    local symbol = self:is_folded(node) and "fold_closed"
      or node:depth() == 1 and "fold_open"
      or is_last and "last"
      or "middle"
    symbol = node:depth() == 1 and node:is_leaf() and "ws" or symbol
    indent:add(symbol)
    self:item(node, section, indent)
    indent:del()
  end

  if self:is_folded(node) then
    return -- don't render children
  end

  indent:add((is_last or node:depth() == 1) and "ws" or "top")

  for i, n in ipairs(node.children or {}) do
    self:node(n, section, indent, i == #node.children)
  end

  indent:del()
end

--- Returns the item and node at the given row.
--- For a group, only the node is returned.
--- The representative item used to format a group is available as `node.item`.
---@param row number
function M:at(row)
  return self._locations[row] or {}
end

---@param node trouble.Node
---@param section trouble.Section.opts
---@param indent trouble.Indent
function M:item(node, section, indent)
  local item = node.item
  if not item then
    return
  end
  local is_group = node.group ~= nil
  local row = self:row()
  local format_string = node.group and node.group.format or section.format
  local cache_key = node:depth() .. ":" .. format_string

  ---@type TextSegment[]?
  local segments = not is_group and self._segments[item] and self._segments[item][cache_key]

  if not self.opts.indent_guides then
    indent = indent:indent()
  end
  if self._opts.indent ~= false then
    self:append(indent)
  end
  if segments then
    self:append(segments)
  else
    local format = Format.format(format_string, { item = item, node = node, opts = self.opts })
    indent:multi_line()
    for _, ff in ipairs(format) do
      local text = self._opts.multiline and ff.text or ff.text:gsub("[\n\r]+", " ")
      local offset ---@type number? start column of the first line
      local first ---@type string? first line
      if ff.hl == "ts" then
        local lang = item:get_lang()
        if lang then
          ff.hl = "ts." .. lang
        else
          ff.hl = nil
        end
      end
      for l, line in Util.lines(text) do
        if l == 1 then
          first = line
        else
          -- PERF: most items are single line, so do heavy lifting only when more than one line
          offset = offset or (self:col({ display = true }) - vim.fn.strdisplaywidth(first or ""))
          self:nl()
          self:append(indent)
          local indent_width = indent:width({ display = true })
          -- align to item column
          if offset > indent_width then
            self:append((" "):rep(offset - indent_width))
          end
        end
        self:append(line, {
          hl = ff.hl,
          line = l,
        })
      end
    end
    -- NOTE:
    -- * don't cache groups, since they can contain aggregates.
    -- * don't cache multi-line items
    -- * don't cache the indent part of the line
    if not is_group and self:row() == row then
      self._segments[item] = self._segments[item] or {}
      self._segments[item][cache_key] =
        vim.list_slice(self._lines[#self._lines], self._opts.indent == false and 1 or (#indent + 1))
    end
  end

  -- Every continuation row points to the same node for cursor actions.
  -- Navigation counts only first_line rows so multiline results count once.
  for r = row, self:row() do
    self._locations[r] = {
      first_line = r == row,
      item = not is_group and item or nil,
      node = node,
    }
  end

  self:nl()
end

return M
