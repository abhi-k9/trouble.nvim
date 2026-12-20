local Cache = require("trouble.cache")
local Filter = require("trouble.filter")
local Item = require("trouble.item")
local Path = require("trouble.path")
local Promise = require("trouble.promise")
local Util = require("trouble.util")

---@class trouble.Source.lsp: trouble.Source
---@diagnostic disable-next-line: missing-fields
local M = {}

function M.setup()
  vim.api.nvim_create_autocmd({ "LspAttach", "LspDetach", "BufFilePost" }, {
    group = vim.api.nvim_create_augroup("trouble.lsp.identity", { clear = true }),
    callback = function(ev)
      Cache.symbols[ev.buf] = nil
      Cache.locations:clear()
    end,
  })
  vim.api.nvim_create_autocmd({ "BufDelete", "TextChanged", "TextChangedI" }, {
    group = vim.api.nvim_create_augroup("trouble.lsp.buf", { clear = true }),
    callback = function(ev)
      local buf = ev.buf
      Cache.symbols[buf] = nil
      if vim.api.nvim_buf_is_valid(ev.buf) and vim.api.nvim_buf_is_loaded(ev.buf) and vim.bo[ev.buf].buftype == "" then
        Cache.locations:clear()
      end
    end,
  })
end

M.config = {
  modes = {
    lsp_document_symbols = {
      title = "{hl:Title}Document Symbols{hl} {count}",
      desc = "document symbols",
      events = {
        "BufEnter",
        -- Cursor movement reuses the buffer's symbol cache. Text edits and
        -- client attach/detach events invalidate it in setup().
        { event = "TextChanged", main = true },
        { event = "CursorMoved", main = true },
        { event = "LspAttach", main = true },
        { event = "LspDetach", main = true },
        { event = "BufFilePost", main = true },
      },
      source = "lsp.document_symbols",
      groups = {
        { "filename", format = "{file_icon} {filename} {count}" },
      },
      sort = { "filename", "pos", "text" },
      format = "{kind_icon} {symbol.name} {text:Comment} {pos}",
    },
    lsp_base = {
      events = {
        "BufEnter",
        { event = "CursorHold", main = true },
        { event = "LspAttach", main = true },
        { event = "LspDetach", main = true },
        { event = "BufFilePost", main = true },
      },
      groups = {
        { "filename", format = "{file_icon} {filename} {count}" },
      },
      sort = { "filename", "pos", "text" },
      format = "{text:ts} ({item.client}) {pos}",
    },
    lsp = {
      desc = "LSP definitions, references, implementations, type definitions, declarations, and incoming and outgoing calls",
      sections = {
        "lsp_definitions",
        "lsp_references",
        "lsp_implementations",
        "lsp_type_definitions",
        "lsp_declarations",
        "lsp_incoming_calls",
        "lsp_outgoing_calls",
      },
    },
  },
}

for _, mode in ipairs({ "incoming_calls", "outgoing_calls" }) do
  M.config.modes["lsp_" .. mode] = {
    mode = "lsp_base",
    title = "{hl:Title}" .. Util.camel(mode, " ") .. "{hl} {count}",
    desc = Util.camel(mode, " "),
    source = "lsp." .. mode,
    format = "{kind_icon} {text:ts} {pos} {hl:Title}{item.client:Title}{hl}",
  }
end

for _, mode in ipairs({ "definitions", "references", "implementations", "type_definitions", "declarations", "command" }) do
  M.config.modes["lsp_" .. mode] = {
    auto_jump = true,
    mode = "lsp_base",
    title = "{hl:Title}" .. Util.camel(mode, " ") .. "{hl} {count}",
    source = "lsp." .. mode,
    desc = Util.camel(mode, " "):lower(),
  }
end

---@class trouble.lsp.Response<R,P>: {client: vim.lsp.Client, result?: R, err?: lsp.ResponseError|boolean, params: P}

---@param method string
---@param params? table|fun(client:vim.lsp.Client):table
---@param opts? {client?:vim.lsp.Client, buf?:number, on_error?:fun()}
function M.request(method, params, opts)
  opts = opts or {}
  local buf = opts.buf or vim.api.nvim_get_current_buf()
  ---@type vim.lsp.Client[]
  local clients = opts.client and { opts.client } or vim.lsp.get_clients({ method = method, bufnr = buf })

  ---@param client vim.lsp.Client
  return Promise.all(vim.tbl_map(function(client)
    return Promise.new(function(resolve)
      local p = type(params) == "function" and params(client) or params --[[@as table]]
      -- Detach can race dispatch. A failed client must settle its own slot
      -- without rejecting successful replies from other clients.
      local ok, sent = pcall(client.request, client, method, p, function(err, result)
        resolve({ client = client, result = result, err = err, params = p })
      end, buf)
      if not ok or not sent then
        resolve({ client = client, params = p, err = true })
      end
    end)
  end, clients)):next(function(results)
    ---@param v trouble.lsp.Response<any,any>
    return vim.tbl_filter(function(v)
      if v.err and opts.on_error then
        opts.on_error()
      end
      return not v.err and type(v.result) == "table"
    end, results)
  end)
end

-- The source also supports direct calls outside a section (no generation).
---@param ctx? trouble.Source.ctx
local function cancelled(ctx)
  return ctx and ctx.is_current and not ctx.is_current()
end

---@param method string
---@param cb trouble.Source.Callback
---@param ctx trouble.Source.ctx
---@param opts? {context?:any, params?:table<string,any>}
function M.get_locations(method, cb, ctx, opts)
  local win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_get_current_buf()
  local cursor = vim.api.nvim_win_get_cursor(win)
  opts = opts or {}
  ---@type fun(client:vim.lsp.Client):lsp.TextDocumentPositionParams
  local params = function(client)
    local ret = opts.params or vim.lsp.util.make_position_params(win, client.offset_encoding)
    ---@diagnostic disable-next-line: inject-field
    ret.context = ret.context or opts.context or nil
    return ret
  end

  -- Capture the request position now. A reply may arrive after the user has
  -- moved to a different window or buffer.
  local name = vim.api.nvim_buf_get_name(buf)
  local origin = { cursor = cursor, filename = Path.resolve(name) }
  local cache = Cache.locations.data
  local id
  -- Execute commands every time since servers can use them to perform work.
  if method ~= "workspace/executeCommand" then
    id = vim.inspect({ method, buf, vim.api.nvim_buf_get_changedtick(buf), cursor, opts, ctx.opts.params })
    if cache[id] then
      return cb(cache[id])
    end
  end

  -- Partial results are useful to display, but the next refresh must retry
  -- failed clients. A successful empty list is still a valid cache entry.
  M.request(method, params, {
    on_error = function()
      id = nil
    end,
  }):next(
    ---@param results trouble.lsp.Response<lsp.Loc>[]
    function(results)
      if cancelled(ctx) then
        return
      end
      if not vim.api.nvim_buf_is_valid(buf) or vim.api.nvim_buf_get_name(buf) ~= name then
        return cb({})
      end
      local items = {} ---@type trouble.Item[]
      for _, resp in ipairs(results) do
        vim.list_extend(items, M.get_items(resp.client, resp.result, ctx.opts.params, origin))
      end
      -- clear() replaces the backing table. A reply for the old table must
      -- never repopulate the cache after an intervening edit.
      if id and Cache.locations.data == cache then
        Cache.locations[id] = items
      end
      cb(items)
    end
  )
end

M.get = {}

---@param cb trouble.Source.Callback
---@param ctx? trouble.Source.ctx
function M.get.document_symbols(cb, ctx)
  local buf = vim.api.nvim_get_current_buf()
  local tick = vim.api.nvim_buf_get_changedtick(buf)
  local snapshot = Cache.symbols[buf]
  if not snapshot or snapshot.tick ~= tick then
    snapshot = { tick = tick }
    Cache.symbols[buf] = snapshot
  elseif snapshot.items then
    return cb(snapshot.items)
  end

  -- Views can request the same snapshot concurrently. Each gets a reply,
  -- but only the most recent request may populate the shared cache.
  local request = {}
  snapshot.request = request

  ---@type lsp.DocumentSymbolParams
  local params = { textDocument = vim.lsp.util.make_text_document_params() }

  ---@alias lsp.Symbol lsp.SymbolInformation|lsp.DocumentSymbol

  M.request("textDocument/documentSymbol", params, {
    on_error = function()
      if snapshot.request == request then
        snapshot.request = nil
      end
    end,
  }):next(
    ---@param results trouble.lsp.Response<lsp.SymbolInformation[]|lsp.DocumentSymbol[]>[]
    function(results)
      if cancelled(ctx) then
        return
      end
      -- Text edits and client changes retire the snapshot, even if the buffer
      -- number is still valid. Check changedtick before converting positions.
      if
        vim.tbl_isempty(results)
        or Cache.symbols[buf] ~= snapshot
        or not vim.api.nvim_buf_is_loaded(buf)
        or vim.api.nvim_buf_get_changedtick(buf) ~= tick
      then
        return cb({})
      end
      local items = {} ---@type trouble.Item[]

      for _, res in ipairs(results) do
        vim.list_extend(items, M.results_to_items(res.client, res.result, params.textDocument.uri))
      end
      if snapshot.request == request then
        snapshot.items = items
      end
      cb(items)
    end
  )
end

---@param cb trouble.Source.Callback
---@param incoming boolean
---@param ctx? trouble.Source.ctx
function M.call_hierarchy(cb, incoming, ctx)
  local win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_get_current_buf()
  M.request("textDocument/prepareCallHierarchy", function(client)
    return vim.lsp.util.make_position_params(win, client.offset_encoding)
  end)
    :next(
      ---@param results trouble.lsp.Response<lsp.CallHierarchyItem[]>[]
      function(results)
        -- The prepare step may outlive the originating view or buffer.
        if cancelled(ctx) or not vim.api.nvim_buf_is_loaded(buf) then
          return {}
        end
        local requests = {} ---@type trouble.Promise[]
        for _, res in ipairs(results or {}) do
          for _, chi in ipairs(res.result) do
            requests[#requests + 1] = M.request(
              ("callHierarchy/%sCalls"):format(incoming and "incoming" or "outgoing"),
              { item = chi },
              { client = res.client, buf = buf }
            )
          end
        end
        return Promise.all(requests)
      end
    )
    :next(
      ---@param responses trouble.lsp.Response<(lsp.CallHierarchyIncomingCall|lsp.CallHierarchyOutgoingCall)[]>[][]
      function(responses)
        if cancelled(ctx) then
          return
        end
        local items = {} ---@type trouble.Item[]

        for _, results in ipairs(responses) do
          for _, res in ipairs(results) do
            local client = res.client
            local calls = res.result
            local todo = {} ---@type lsp.ResultItem[]

            for _, call in ipairs(calls) do
              todo[#todo + 1] = call.to or call.from
            end
            vim.list_extend(items, M.results_to_items(client, todo))
          end
        end

        if incoming then
          -- for incoming calls, we actually want the call locations, not just the caller
          -- but we use the caller's item text as the call location text
          local texts = {} ---@type table<lsp.CallHierarchyItem, string>
          for _, item in ipairs(items) do
            texts[item.item.symbol] = item.item.text
          end

          items = {}
          for _, results in ipairs(responses) do
            for _, res in ipairs(results) do
              local client = res.client
              local calls = res.result
              local todo = {} ---@type lsp.ResultItem[]

              for _, call in ipairs(calls) do
                for _, r in ipairs(call.fromRanges or {}) do
                  local t = vim.deepcopy(call.from) --[[@as lsp.ResultItem]]
                  t.location = { range = r or call.from.selectionRange or call.from.range, uri = call.from.uri }
                  t.text = texts[call.from]
                  todo[#todo + 1] = t
                end
              end
              vim.list_extend(items, M.results_to_items(client, todo))
            end
          end
        end
        cb(items)
      end
    )
end

---@param cb trouble.Source.Callback
---@param ctx? trouble.Source.ctx
function M.get.incoming_calls(cb, ctx)
  M.call_hierarchy(cb, true, ctx)
end

---@param cb trouble.Source.Callback
---@param ctx? trouble.Source.ctx
function M.get.outgoing_calls(cb, ctx)
  M.call_hierarchy(cb, false, ctx)
end

---@param client vim.lsp.Client
---@param locations? lsp.Location[]|lsp.LocationLink[]|lsp.Location
---@param opts? {include_current?:boolean}
---@param origin? {cursor:trouble.Pos, filename:string}
function M.get_items(client, locations, opts, origin)
  opts = opts or {}
  locations = locations or {}
  locations = vim.islist(locations) and locations or { locations }
  ---@cast locations (lsp.Location|lsp.LocationLink)[]

  -- Filtering, sorting and the per-section display limit belong to the
  -- section and its tree. A late location may be the only matching result.
  local items = M.locations_to_items(client, locations)

  local cursor = origin and origin.cursor or vim.api.nvim_win_get_cursor(0)
  local fname = origin and origin.filename or Path.resolve(vim.api.nvim_buf_get_name(0))

  if not opts.include_current then
    ---@param item trouble.Item
    items = vim.tbl_filter(function(item)
      return not (item.filename == fname and Filter.overlaps(cursor, item, { lines = true }))
    end, items)
  end

  return items
end

---@alias lsp.Loc lsp.Location|lsp.LocationLink
---@param client vim.lsp.Client
---@param locs lsp.Loc[]
---@return trouble.Item[]
function M.locations_to_items(client, locs)
  local ranges = M.locations_to_ranges(client, locs)
  return vim.tbl_map(function(loc)
    return M.range_to_item(client, ranges[loc])
  end, locs)
end

---@param client vim.lsp.Client
---@param range trouble.Range.lsp
---@return trouble.Item
function M.range_to_item(client, range)
  return Item.new({
    buf = range.buf,
    filename = range.filename,
    pos = range.pos,
    end_pos = range.end_pos,
    source = "lsp",
    item = {
      client_id = client.id,
      client = client.name,
      location = range.location,
      text = range.line and vim.trim(range.line) or nil,
    },
  })
end

local kinds = nil ---@type table<lsp.SymbolKind, string>

--- Gets the original symbol kind name from its number.
--- Some plugins override the symbol kind names, so this function is needed to get the original name.
---@param kind lsp.SymbolKind
---@return string
function M.symbol_kind(kind)
  if not kinds then
    kinds = {}
    for k, v in pairs(vim.lsp.protocol.SymbolKind) do
      if type(v) == "number" then
        kinds[v] = k
      end
    end
  end
  return kinds[kind]
end

---@alias lsp.ResultItem lsp.Symbol|lsp.CallHierarchyItem|{text?:string}
---@param client vim.lsp.Client
---@param results lsp.ResultItem[]
---@param default_uri? string
function M.results_to_items(client, results, default_uri)
  local items = {} ---@type trouble.Item[]
  local locs = {} ---@type lsp.Loc[]
  local processed = {} ---@type table<lsp.ResultItem, {loc:lsp.Loc, range?:lsp.Loc}>

  ---@param result lsp.ResultItem
  local function process(result)
    local uri = result.location and result.location.uri or result.uri or default_uri
    local loc = result.location or { range = result.selectionRange or result.range, uri = uri }
    if not loc.uri then
      loc = vim.tbl_extend("force", loc, { uri = assert(uri, "Missing URI in LSP result") })
    end
    -- Jump to the selection, but use the enclosing range for cursor tracking.
    ---@type lsp.Location?
    local range = result.range and { range = result.range, uri = uri } or nil
    processed[result] = { loc = loc, range = range }
    locs[#locs + 1] = loc
    if range then
      locs[#locs + 1] = range
    end
    for _, child in ipairs(result.children or {}) do
      process(child)
    end
  end

  for _, result in ipairs(results) do
    process(result)
  end

  -- Convert all locations in a batch so symbols in the same file share one
  -- line lookup. The second walk rebuilds parent links between Trouble items.
  local ranges = M.locations_to_ranges(client, locs)

  ---@param result lsp.ResultItem
  local function add(result)
    local loc = processed[result].loc
    local range = processed[result].range

    local item = M.range_to_item(client, ranges[loc])
    item.item.kind = M.symbol_kind(result.kind) or tostring(result.kind)
    local id = { item.buf, item.pos[1], item.pos[2], item.end_pos[1], item.end_pos[2], item.kind }
    item.id = table.concat(id, "|")
    item.range = range and ranges[range] or nil
    -- A client may reuse the same response. Keep the tree on Trouble items
    -- without removing children from the provider's table.
    item.item.symbol = result.children and vim.tbl_extend("force", {}, result) or result
    if result.children then
      item.item.symbol.children = nil
    end
    -- The position conversion already read this line. Keep the text from
    -- the symbol's byte column onward unless the caller supplied a label.
    item.item.text = result.text or ranges[loc].line:sub(item.pos[2] + 1)
    items[#items + 1] = item
    for _, child in ipairs(result.children or {}) do
      item:add_child(add(child))
    end
    return item
  end

  for _, result in ipairs(results) do
    add(result)
  end

  return items
end

---@class trouble.Range.lsp: trouble.Range
---@field buf? number
---@field filename string
---@field location lsp.Loc
---@field client vim.lsp.Client
---@field line string

---@param client vim.lsp.Client
---@param locs lsp.Loc[]
function M.locations_to_ranges(client, locs)
  local todo = {} ---@type table<string, {locs:lsp.Loc[], rows:table<number,number>}>
  for _, d in ipairs(locs) do
    local uri = d.uri or d.targetUri
    local range = d.range or d.targetSelectionRange
    todo[uri] = todo[uri] or { locs = {}, rows = {} }
    table.insert(todo[uri].locs, d)
    local from = range.start.line + 1
    local to = range["end"].line + 1
    todo[uri].rows[from] = from
    todo[uri].rows[to] = to
  end

  local ret = {} ---@type table<lsp.Loc,trouble.Range.lsp>

  for uri, t in pairs(todo) do
    local buf = Util.uri.to_buf(uri)
    local filename = Util.uri.to_fname(uri)
    local lines = Util.get_lines({ rows = vim.tbl_keys(t.rows), buf = buf }) or {}
    for _, loc in ipairs(t.locs) do
      local range = loc.range or loc.targetSelectionRange
      local line = lines[range.start.line + 1] or ""
      local end_line = lines[range["end"].line + 1] or ""
      -- LSP character offsets use the client encoding. Neovim cursors use byte columns.
      local encoding = client.offset_encoding
      local pos = { range.start.line + 1, vim.str_byteindex(line, encoding, range.start.character, false) }
      local end_pos = { range["end"].line + 1, vim.str_byteindex(end_line, encoding, range["end"].character, false) }
      ret[loc] = {
        buf = buf,
        filename = filename,
        pos = pos,
        end_pos = end_pos,
        source = "lsp",
        client = client,
        location = loc,
        line = line,
      }
    end
  end
  return ret
end

---@param cb trouble.Source.Callback
---@param ctx trouble.Source.ctx
function M.get.command(cb, ctx)
  local err = "Missing command params for `lsp_command`.\n"
    .. "You need to specify `opts.params = {command = 'the_command', arguments = {}}`"
  local params = ctx.opts.params
  if not params or not params.command then
    Util.error(err)
    return cb({})
  end
  M.get_locations("workspace/executeCommand", cb, ctx, { params = params })
end

---@param ctx trouble.Source.ctx
---@param cb trouble.Source.Callback
function M.get.references(cb, ctx)
  local params = ctx.opts.params or {}
  M.get_locations("textDocument/references", cb, ctx, {
    context = {
      includeDeclaration = params.include_declaration ~= false,
    },
  })
end

---@param cb trouble.Source.Callback
---@param ctx trouble.Source.ctx
function M.get.definitions(cb, ctx)
  M.get_locations("textDocument/definition", cb, ctx)
end

---@param cb trouble.Source.Callback
---@param ctx trouble.Source.ctx
function M.get.implementations(cb, ctx)
  M.get_locations("textDocument/implementation", cb, ctx)
end

-- Type Definitions
---@param cb trouble.Source.Callback
---@param ctx trouble.Source.ctx
function M.get.type_definitions(cb, ctx)
  M.get_locations("textDocument/typeDefinition", cb, ctx)
end

-- Declaration
---@param cb trouble.Source.Callback
---@param ctx trouble.Source.ctx
function M.get.declarations(cb, ctx)
  M.get_locations("textDocument/declaration", cb, ctx)
end

return M
