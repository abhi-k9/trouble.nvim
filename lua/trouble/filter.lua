local Path = require("trouble.path")
local M = {}

---@class trouble.ViewFilter.opts
---@field id? string
---@field template? string
---@field data? table<string, any>
---@field toggle? boolean
---@field del? boolean

---@class trouble.ViewFilter
---@field id string
---@field filter trouble.Filter
---@field template? string
---@field data? table<string, any>

---@param opts? {lines:boolean}
---@param range trouble.Range
---@param pos trouble.Pos
function M.overlaps(pos, range, opts)
  if opts and opts.lines then
    return pos[1] >= range.pos[1] and pos[1] <= range.end_pos[1]
  else
    return (pos[1] > range.pos[1] or (pos[1] == range.pos[1] and pos[2] >= range.pos[2]))
      and (pos[1] < range.end_pos[1] or (pos[1] == range.end_pos[1] and pos[2] <= range.end_pos[2]))
  end
end

---@alias trouble.Filter.ctx {opts:trouble.Config, main?:trouble.Main}
---@alias trouble.FilterFn fun(item:trouble.Item, value: any, ctx:trouble.Filter.ctx): boolean
---@class trouble.Filters: {[string]: trouble.FilterFn}
M.filters = {
  buf = function(item, buf, ctx)
    if buf == 0 then
      local main = ctx.main
      return main and (main.filename == Path.key(item) or (main.buf and main.buf == item.buf)) or false
    end
    return item.buf == buf
  end,
  ---@param fts string|string[]
  ft = function(item, fts, _)
    fts = type(fts) == "table" and fts or { fts }
    -- Use the same target as the preview even if a delayed result outlives
    -- its buffer. Plain provider tables can only supply a live buffer.
    local ft
    if type(item.get_ft) == "function" then
      ft = item:get_ft()
    elseif Path.buffer(item) then
      ft = vim.bo[item.buf].filetype
    end
    return ft and vim.tbl_contains(fts, ft) or false
  end,
  range = function(item, _, ctx)
    local main = ctx.main
    if not main or (main.buf ~= item.buf) then
      return false
    end
    return M.overlaps(main.cursor, item.range or item, { lines = true })
  end,
  ["not"] = function(item, filter, ctx)
    ---@cast filter trouble.Filter
    return not M.is(item, filter, ctx)
  end,
  any = function(item, any, ctx)
    ---@cast any trouble.Filter[]
    for k, f in pairs(any) do
      if type(k) == "string" then
        f = { [k] = f }
      end
      if M.is(item, f, ctx) then
        return true
      end
    end
    return false
  end,
}

---@param item trouble.Item
---@param filter trouble.Filter
---@param ctx trouble.Filter.ctx
function M.is(item, filter, ctx)
  -- Lists combine predicates with AND. The named `any` and `not` filters
  -- recurse through this function to compose alternatives and exclusions.
  if type(filter) == "table" and vim.islist(filter) then
    for _, f in ipairs(filter) do
      if not M.is(item, f, ctx) then
        return false
      end
    end
    return true
  end

  filter = type(filter) == "table" and filter or { filter }
  for k, v in pairs(filter) do
    ---@type trouble.FilterFn?
    local filter_fn = ctx.opts.filters and ctx.opts.filters[k] or M.filters[k]
    if filter_fn then
      if not filter_fn(item, v, ctx) then
        return false
      end
    elseif type(k) == "number" then
      if type(v) == "function" then
        if not v(item) then
          return false
        end
      elseif not item[v] then
        return false
      end
    elseif type(v) == "table" then
      if not vim.tbl_contains(v, item[k]) then
        return false
      end
    elseif item[k] ~= v then
      return false
    end
  end
  return true
end

---@param items trouble.Item[]
---@param filter? trouble.Filter
---@param ctx trouble.Filter.ctx
function M.filter(items, filter, ctx)
  -- fast path for empty filter
  if not filter or (type(filter) == "table" and vim.tbl_isempty(filter)) then
    return items, {}
  end
  -- A top-level function transforms the whole list. A function inside a
  -- filter table is a predicate on one item (see is above).
  if type(filter) == "function" then
    return filter(items)
  end
  local ret = {} ---@type trouble.Item[]
  for _, item in ipairs(items) do
    if M.is(item, filter, ctx) then
      ret[#ret + 1] = item
    end
  end
  return ret
end

return M
