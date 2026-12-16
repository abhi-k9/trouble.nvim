local Filter = require("trouble.filter")
local Path = require("trouble.path")

local M = {}

---@alias trouble.Sort.ctx {opts:trouble.Config, main?:trouble.Main}

---@type table<string, trouble.SorterFn>
M.sorters = { filename = Path.key }

-- Compare start coordinates first, followed by the end of the range.
local function compare_position(a, b)
  for _, field in ipairs({ "pos", "end_pos" }) do
    local left, right = a[field] or a.pos, b[field] or b.pos
    for i = 1, 2 do
      local x, y = left[i] or a.pos[i], right[i] or b.pos[i]
      if x ~= y then
        return x < y
      end
    end
  end
end

---@param items trouble.Item[]
---@param opts? trouble.Sort[]
---@param ctx trouble.Sort.ctx
function M.sort(items, opts, ctx)
  if not opts or #opts == 0 then
    return items
  end

  local order = {}
  local keys = {} ---@type table<trouble.Item, any[]>
  local desc = {} ---@type boolean[]

  -- pre-compute fields
  local fields = {} ---@type trouble.Sort[]
  for f, field in ipairs(opts) do
    if field.field then
      ---@diagnostic disable-next-line: no-unknown
      local sorter = ctx.opts.sorters and ctx.opts.sorters[field.field] or M.sorters[field.field]
      if sorter then
        fields[f] = { sorter = sorter }
      else
        fields[f] = { field = field.field, position = field.field == "pos" }
      end
    else
      fields[f] = field
    end
    desc[f] = field.desc or false
  end

  -- pre-compute keys
  for index, item in ipairs(items) do
    order[item] = index
    local item_keys = {} ---@type any[]
    for f, field in ipairs(fields) do
      local key = nil
      if field.position then
        key = item
      elseif field.sorter then
        key = field.sorter(item)
      elseif field.field then
        ---@diagnostic disable-next-line: no-unknown
        key = item[field.field]
      elseif field.filter then
        key = Filter.is(item, field.filter, ctx)
      end
      if type(key) == "boolean" then
        key = key and 0 or 1
      end
      item_keys[f] = key
    end
    keys[item] = item_keys
  end

  -- A source may cache and share this list across views. Sort a copy and use
  -- the input index to preserve the order of ties in Lua's unstable sort.
  items = vim.list_slice(items)
  table.sort(items, function(a, b)
    local ka = keys[a]
    local kb = keys[b]
    for i = 1, #fields do
      local fa = ka[i]
      local fb = kb[i]
      if fields[i].position then
        local less = compare_position(a, b)
        if less ~= nil then
          return less ~= desc[i]
        end
      elseif fa ~= fb then
        if fa == nil or fb == nil then
          return fb == nil
        end
        if desc[i] then
          return fa > fb
        else
          return fa < fb
        end
      end
    end
    return order[a] < order[b]
  end)
  return items
end

return M
