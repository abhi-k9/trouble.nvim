---@diagnostic disable: inject-field
local Item = require("trouble.item")

---@class trouble.Source.diagnostics: trouble.Source
local M = {}

M.highlights = {
  Message = "TroubleText",
  ItemSource = "Comment",
  Code = "Comment",
}

M.config = {
  modes = {
    workspace_diagnostics = {
      mode = "diagnostics",
      desc = "Workspace Diagnostics",
      source = "workspace_diagnostics",
      open_no_results = true,
    },
    diagnostics = {
      desc = "diagnostics",
      events = { "DiagnosticChanged", "BufEnter", "BufWipeout" },
      source = "diagnostics",
      groups = {
        -- { format = "{hl:Special}󰚢 {hl} {hl:Title}Diagnostics{hl} {count}" },
        -- { "severity", format = "{severity_icon} {severity} {count}" },
        -- { "dirname", format = "{hl:Special} {hl} {dirname} {count}" },
        { "directory" },
        { "filename", format = "{file_icon} {basename} {count}" },
      },
      sort = { "severity", "filename", "pos", "message" },
      format = "{severity_icon} {message:md} {item.source} {code} {pos}",
      -- filter = {
      -- ["not"] = {
      --   any = {
      --     { severity = vim.diagnostic.severity.ERROR },
      --     { buf = 0 },
      --   },
      -- },
      -- function(item)
      --   return item.filename:find((vim.loop or vim.uv).cwd(), 1, true)
      -- end,
      -- },
    },
    -- {
    --   -- error from all files
    --   source = "diagnostics",
    --   groups = { "severity", "code", "filename" },
    --   filter = {
    --     -- severity = 1,
    --   },
    --   sort = { "filename", "pos" },
    --   format = "sig {severity_sign} {severity} file: {filename} pos: {pos}",
    -- },
    -- {
    --   -- diagnostics from current buffer
    --   source = "diagnostics",
    --   groups = { "severity", "filename" },
    --   filter = {
    --     buf = 0,
    --   },
    --   sort = { "pos" },
    -- },
  },
}

-- Positive keys hold one buffer's items. Key 0 is the combined unsorted list.
-- `ordered` holds per-buffer severity buckets, and `workspace_order` caches
-- their merge. Buffer changes invalidate both combined lists.
---@type table<number, trouble.Item[]>
local cache = {}
local ordered = {}
local workspace_order

-- Each buffer has a single filename. Within each severity, concatenating
-- the sorted buffer slices in filename order gives the full workspace order.
local function sorted_workspace(sort, ctx)
  if workspace_order then
    return workspace_order
  end
  local buffers = {}
  local severities = {}
  for buf, items in pairs(cache) do
    if buf ~= 0 and #items > 0 then
      buffers[#buffers + 1] = buf
      if not ordered[buf] then
        local groups = {}
        for _, item in ipairs(require("trouble.sort").sort(items, sort, ctx)) do
          local severity = item.severity
          groups[severity] = groups[severity] or {}
          table.insert(groups[severity], item)
        end
        ordered[buf] = groups
      end
      for severity in pairs(ordered[buf]) do
        severities[severity] = true
      end
    end
  end
  table.sort(buffers, function(a, b)
    return cache[a][1].filename < cache[b][1].filename
  end)
  workspace_order = {}
  local levels = vim.tbl_keys(severities)
  table.sort(levels)
  for _, severity in ipairs(levels) do
    for _, buf in ipairs(buffers) do
      local items = ordered[buf][severity]
      if items then
        vim.list_extend(workspace_order, items)
      end
    end
  end
  return workspace_order
end

---@param diagnostics vim.Diagnostic[]
local function to_items(diagnostics)
  local items = vim.tbl_map(M.item, diagnostics)
  Item.add_id(items, { "item.source", "severity", "code" })
  return items
end

function M.setup()
  local group = vim.api.nvim_create_augroup("trouble.diagnostics", { clear = true })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    callback = function(event)
      cache[event.buf], cache[0], ordered[event.buf], workspace_order = nil, nil, nil, nil
    end,
  })
  vim.api.nvim_create_autocmd({ "DiagnosticChanged", "BufFilePost" }, {
    group = group,
    callback = function(event)
      -- NOTE: unfortunately, we can't use the event.data.diagnostics table here,
      -- since multiple namespaces exist and we can't tell which namespace the
      -- diagnostics are from.
      cache[event.buf] = to_items(vim.diagnostic.get(event.buf))
      cache[0], ordered[event.buf], workspace_order = nil, nil, nil
    end,
  })
  local by_buf = {} ---@type table<number, vim.Diagnostic[]>
  for _, diag in ipairs(vim.diagnostic.get()) do
    local buf = diag.bufnr
    if buf and vim.api.nvim_buf_is_valid(buf) then
      by_buf[buf] = by_buf[buf] or {}
      table.insert(by_buf[buf], diag)
    end
  end
  cache, ordered, workspace_order = {}, {}, nil
  for buf, diagnostics in pairs(by_buf) do
    cache[buf] = to_items(diagnostics)
  end
end

---@param diag vim.Diagnostic
function M.item(diag)
  return Item.new({
    source = "diagnostics",
    buf = diag.bufnr,
    pos = { diag.lnum + 1, diag.col },
    end_pos = { diag.end_lnum and (diag.end_lnum + 1) or nil, diag.end_col },
    item = diag,
  })
end

local default_sort = require("trouble.spec").sort(M.config.modes.diagnostics.sort)

---@param cb trouble.Source.Callback
---@param ctx trouble.Source.ctx
function M.get(cb, ctx)
  -- In a mode filter, buf=0 means the editor buffer that opened the view.
  -- Resolve it before looking in the cache, where 0 means all buffers.
  local buf = type(ctx.opts.filter) == "table" and ctx.opts.filter.buf or nil

  if buf == 0 then
    buf = ctx.main.buf
  end

  if not buf and not ctx.opts.sorters and ctx.sort and vim.deep_equal(ctx.sort, default_sort) then
    return cb(sorted_workspace(ctx.sort, ctx), true)
  end
  if buf then
    cb(cache[buf] or {})
  else
    if not cache[0] then
      cache[0] = {}
      for b, items in pairs(cache) do
        if b ~= 0 then
          if vim.api.nvim_buf_is_valid(b) then
            for _, item in ipairs(items) do
              table.insert(cache[0], item)
            end
          else
            cache[b] = nil
          end
        end
      end
    end
    cb(cache[0])
  end
end

return M
