local Cache = require("trouble.cache")
local Path = require("trouble.path")
local Util = require("trouble.util")

-- Every source supplies the same cursor coordinates (one-based row, zero-based
-- byte column). Keep provider-specific fields in item for filters and templates.
---@alias trouble.Pos {[1]:number, [2]:number}
---@class trouble.Range
---@field pos trouble.Pos
---@field end_pos trouble.Pos

---@class trouble.Item: {[string]: any}
---@field id? string
---@field parent? trouble.Item
---@field buf? number
---@field filename string
---@field cwd? string Directory supplied by the picker
---@field _path? string Absolute target of a relative filename
---@field _unnamed? boolean
---@field pos trouble.Pos (1,0)-indexed
---@field end_pos? trouble.Pos (1,0)-indexed
---@field item table<string,any>
---@field source string
---@field cache table<string,any>
---@field range? trouble.Range
local M = {}

---@param opts trouble.Item | {filename?:string}
function M.new(opts)
  local self = opts
  assert(self.source, "source is required")
  -- Picker coordinates can be shared with the provider. Keep complete
  -- positions as-is and allocate only when a field needs repair.
  local pos = self.pos
  if not pos or (pos[1] or 0) < 1 or (pos[2] or -1) < 0 then
    self.pos = { math.max(pos and pos[1] or 1, 1), math.max(pos and pos[2] or 0, 0) }
  end
  local last = self.end_pos or self.pos
  if (last[1] or 0) < 1 or (last[2] or -1) < 0 then
    last = { math.max(last[1] or self.pos[1], 1), math.max(last[2] or self.pos[2], 0) }
  end
  self.end_pos = last
  self.item = self.item or {}
  if self.buf == 0 then
    self.buf = (not self.filename or self.filename == "") and vim.api.nvim_get_current_buf() or nil
  end
  if not self.filename or self.filename == "" then
    assert(self.buf, "filename or buffer is required")
    self.filename = vim.api.nvim_buf_is_valid(self.buf) and vim.api.nvim_buf_get_name(self.buf) or ""
    if self.filename == "" then
      self._unnamed = true
      self.filename = "[buffer:" .. self.buf .. "]"
    end
  end
  if not self._unnamed then
    self.filename, self._path = Path.resolve(self.filename, self.cwd)
  end
  local dir, base = Path.key(self):match("^(.*)/([^/]*)$")
  self.dirname, self.basename = dir or "", base or self.filename
  return setmetatable(self, M)
end

---@param items trouble.Item[]
---@param fields? string[]
function M.add_id(items, fields)
  for _, item in ipairs(items) do
    if not item.id then
      local id = {
        item.source,
        Path.key(item),
        item.pos[1] or "",
        item.pos[2] or "",
        item.end_pos[1] or "",
        item.end_pos[2] or "",
      }
      for _, field in ipairs(fields or {}) do
        table.insert(id, item[field] or "")
      end
      item.id = table.concat(id, ":")
    end
  end
end

---@param buf? number Preview buffer containing the file being detected
---@return string?
function M:get_ft(buf)
  if self.buf and vim.api.nvim_buf_is_loaded(self.buf) then
    return vim.bo[self.buf].filetype
  end
  if not self.filename then
    return
  end
  local path = Path.key(self)
  -- Rendering a row has only a filename. Buffer zero may belong to an
  -- unrelated window, and a scratch preview can change between visits.
  if buf and vim.api.nvim_buf_is_loaded(buf) then
    -- Before filetype initialization, some detectors can raise (e.g. the
    -- 0.12 conf fallback). Keep the preview usable with filename detection.
    local ok, ft = pcall(vim.filetype.match, { filename = path, buf = buf })
    if ok then
      return ft
    end
  end
  local ft = Cache.ft[path]
  if ft == nil then
    ft = vim.filetype.match({ filename = path })
    Cache.ft[path] = ft or false
  end
  return ft or nil
end

function M:get_lang(buf)
  local ft = self:get_ft(buf)
  return ft and ft ~= "" and vim.treesitter.language.get_lang(ft) or nil
end

function M:__index(k)
  if type(k) ~= "string" then
    return
  end
  -- Custom sources may use this scratch space. Built-in renderers keep
  -- their own caches, so most items never need to allocate one.
  if k == "cache" then
    self.cache = Cache.new("item")
    return self.cache
  end
  if M[k] then
    return M[k]
  end
  local item = rawget(self, "item")
  ---@cast k string
  if item and item[k] ~= nil then
    return item[k]
  end

  -- Template keys can name nested fields such as symbol.name. Cache a resolved
  -- path on this item because filters and renderers reuse the same lookup.
  local obj = self

  local start = 1
  while type(obj) == "table" do
    local dot = k:find(".", start, true)
    if not dot then
      if start == 1 then
        return
      end
      local ret = obj[k:sub(start)]
      rawset(self, k, ret)
      return ret
    end
    local key = k:sub(start, dot - 1)
    obj = obj[key]
    start = dot + 1
  end
end

---@param item trouble.Item
function M:add_child(item)
  item.parent = self
end

---@param items trouble.Item[]
---@param opts? {mode?:"range"|"full"|"after", multiline?:boolean}
function M.add_text(items, opts)
  opts = opts or {}
  opts.mode = opts.mode or "range"
  local todo = {} ---@type table<string, {buf?:number, rows:number[]}>

  -- Use the same bound when requesting and extracting text. Another item
  -- may have requested rows inside this item's range in the same batch.
  local function last_row(item)
    return opts.multiline and item.end_pos[1] or item.pos[1]
  end

  for _, item in ipairs(items) do
    if not item.item.text and item.filename and (not rawget(item, "_unnamed") or Path.buffer(item)) then
      -- schedule to get the lines
      local key = Path.key(item)
      todo[key] = todo[key] or { rows = {} }
      todo[key].buf = todo[key].buf or Path.buffer(item)
      for r = item.pos[1], last_row(item) do
        table.insert(todo[key].rows, r)
      end
    end
  end

  -- get the lines and range text
  local buf_lines = {} ---@type table<string, table<number, string>>
  local loaded
  for path, t in pairs(todo) do
    if not t.buf then
      loaded = loaded or Path.loaded()
      t.buf = loaded[path]
    end
    buf_lines[path] = Util.get_lines({
      rows = t.rows,
      buf = t.buf,
      path = path,
    }) or {}
  end
  for _, item in ipairs(items) do
    if not item.item.text and item.filename and (not rawget(item, "_unnamed") or Path.buffer(item)) then
      local source = buf_lines[Path.key(item)]
      local lines = {} ---@type string[]
      for row = item.pos[1], last_row(item) do
        local line = source[row] or ""
        if row == item.pos[1] and row == item.end_pos[1] then
          if opts.mode == "after" then
            line = line:sub(item.pos[2] + 1)
          elseif opts.mode == "range" then
            line = line:sub(item.pos[2] + 1, item.end_pos[2])
          end
        elseif row == item.pos[1] then
          line = line:sub(item.pos[2] + 1)
        elseif row == item.end_pos[1] then
          line = line:sub(1, item.end_pos[2]) --[[@as string]]
        end
        if line ~= "" then
          lines[#lines + 1] = line
        end
      end
      item.item.text = table.concat(lines, "\n")
    end
  end
  return items
end

return M
