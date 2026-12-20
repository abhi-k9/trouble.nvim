local Config = require("trouble.config")
local Path = require("trouble.path")
local uv = vim.uv

local M = {}

M.uri = Path.uri

---@param fn function
function M.noautocmd(fn)
  -- Save each caller's setting so nested calls unwind correctly, including
  -- when a buffer or window operation raises an error.
  local ei = vim.o.eventignore
  vim.o.eventignore = "all"
  local ok, err = pcall(fn)
  vim.o.eventignore = ei
  if not ok then
    error(err, 0)
  end
end

function M.is_win()
  return uv.os_uname().sysname:find("Windows") ~= nil
end

---@param opts? {msg?: string}
function M.try(fn, opts)
  local ok, err = pcall(fn)
  if not ok then
    local msg = opts and opts.msg or "Something went wrong:"
    msg = msg .. "\n" .. err
    M.error(msg)
  end
end

---@alias NotifyOpts {level?: number, title?: string, once?: boolean, id?:string}

---@type table<string, any>
local notif_ids = {}

---@param msg string|string[]
---@param opts? NotifyOpts
function M.notify(msg, opts)
  opts = opts or {}
  msg = type(msg) == "table" and table.concat(msg, "\n") or msg
  ---@cast msg string
  msg = vim.trim(msg)
  local ret = vim[opts.once and "notify_once" or "notify"](msg, opts.level, {
    replace = opts.id and notif_ids[opts.id] or nil,
    title = opts.title or "Trouble",
    on_open = function(win)
      vim.wo[win].conceallevel = 3
      vim.wo[win].concealcursor = "n"
      vim.wo[win].spell = false
      vim.treesitter.start(vim.api.nvim_win_get_buf(win), "markdown")
    end,
  })
  if opts.id then
    notif_ids[opts.id] = ret
  end
  return ret
end

---@param msg string|string[]
---@param opts? NotifyOpts
function M.warn(msg, opts)
  M.notify(msg, vim.tbl_extend("keep", { level = vim.log.levels.WARN }, opts or {}))
end

---@param msg string|string[]
---@param opts? NotifyOpts
function M.info(msg, opts)
  M.notify(msg, vim.tbl_extend("keep", { level = vim.log.levels.INFO }, opts or {}))
end

---@param msg string|string[]
---@param opts? NotifyOpts
function M.error(msg, opts)
  M.notify(msg, vim.tbl_extend("keep", { level = vim.log.levels.ERROR }, opts or {}))
end

---@param msg string|string[]
function M.debug(msg, ...)
  if Config.debug then
    if select("#", ...) > 0 then
      local obj = select("#", ...) == 1 and ... or { ... }
      msg = msg .. "\n```lua\n" .. vim.inspect(obj) .. "\n```"
    end
    M.notify(msg, { title = "Trouble (debug)" })
  end
end

---@param buf number
---@param row number
---@param ns number
---@param col number
---@param opts vim.api.keyset.set_extmark
---@param debug_info? any
function M.set_extmark(buf, ns, row, col, opts, debug_info)
  local ok, err = pcall(vim.api.nvim_buf_set_extmark, buf, ns, row, col, opts)
  if not ok and Config.debug then
    M.debug("Failed to set extmark for preview", { info = debug_info, row = row, col = col, opts = opts, error = err })
  end
end

---@param str string
---@param sep? string
function M.camel(str, sep)
  local parts = vim.split(str, "[%.%-%_]")
  ---@diagnostic disable-next-line: no-unknown
  return table.concat(
    vim.tbl_map(function(part)
      return part:sub(1, 1):upper() .. part:sub(2)
    end, parts),
    sep or ""
  )
end

---@param opts? {ms?: number, debounce?: boolean}|number
---@param default Throttle.opts
---@return Throttle.opts
function M.throttle_opts(opts, default)
  opts = opts or {}
  if type(opts) == "number" then
    opts = { ms = opts }
  end
  return vim.tbl_deep_extend("force", default, opts)
end

---@alias Throttle.opts {ms:number, debounce?:boolean, is_running?:fun():boolean}

-- Keep the most recent arguments for a trailing call. Throttling preserves
-- the pending deadline. Debouncing restarts the delay on each call while the
-- callback is idle. Calls that arrive during execution are handled by finish().
---@generic T: fun()
---@param fn T
---@param opts? Throttle.opts
---@return T
---@return fun() cancel Drop pending calls, including one queued on the main loop.
function M.throttle(fn, opts)
  opts = opts or {}
  opts.ms = opts.ms or 20
  local last = 0
  local args = nil ---@type {n?:number}?
  local timer
  local generation = 0
  local running = false -- from run() till end of fn with is_running()
  local schedule

  local function finish()
    if not running then
      return
    end
    running = false
    if args then -- schedule if there are pending args
      schedule()
    end
  end

  local function check()
    if not running then
      return
    end
    if opts.is_running and opts.is_running() then
      -- Fallback for asynchronous callbacks that do not return a promise.
      vim.defer_fn(check, 10)
    else
      finish()
    end
  end

  local function run()
    timer:close()
    timer = nil
    running = true
    last = uv.now()
    local scheduled = generation
    vim.schedule(function()
      if generation ~= scheduled then
        return finish()
      end
      local ok, result = xpcall(function()
        local current = args
        args = nil
        return fn(vim.F.unpack_len(current))
      end, function(err)
        vim.schedule(function()
          M.error(err)
        end)
      end)
      if ok and opts.is_running and type(result) == "table" and type(result.next) == "function" then
        result:next(finish, finish)
      else
        check()
      end
    end)
  end

  function schedule()
    timer = timer or assert(uv.new_timer())
    local now = uv.now()
    local delay = opts.debounce and opts.ms or (opts.ms - (now - last))
    timer:start(math.max(0, delay), 0, run)
  end

  local function cancel()
    generation = generation + 1
    args = nil
    if timer then
      timer:close()
      timer = nil
    end
  end

  local function call(...)
    args = vim.F.pack_len(...)

    if timer and not opts.debounce then
      return
    elseif not running then
      schedule()
    end
  end
  return call, cancel
end

---@param s string
function M.lines(s)
  return M.split(s, "\n")
end

---@param s string
---@param c? string
function M.split(s, c)
  c = c or "\n"
  local pos = 1
  local l = 0
  return function()
    if pos == -1 then
      return
    end
    l = l + 1

    local nl = s:find(c, pos, true)
    if not nl then
      local lastLine = s:sub(pos)
      pos = -1
      return l, lastLine
    end

    local line = s:sub(pos, nl - 1)
    pos = nl + 1
    return l, line
  end
end

-- Buffer reads use zero-based, end-exclusive ranges. Coalesce adjacent rows
-- while leaving gaps alone so two distant matches never copy the whole file.
---@param buf number
---@param rows number[] Sorted, unique, one-based rows.
local function buffer_lines(buf, rows)
  local lines = {}
  local i = 1
  while i <= #rows do
    local first = rows[i]
    while rows[i + 1] == rows[i] + 1 do
      i = i + 1
    end
    for offset, line in ipairs(vim.api.nvim_buf_get_lines(buf, first - 1, rows[i], false)) do
      lines[first + offset - 1] = line
    end
    i = i + 1
  end
  return lines
end

-- For a sparse query, keep only requested lines and stop at the last one.
-- A line (including its CRLF separator) may straddle any chunk boundary.
---@param fd integer
---@param rows? number[]
local function file_lines(fd, rows)
  local stat = assert(uv.fs_fstat(fd))
  if stat.type ~= "file" and stat.type ~= "link" then
    return
  end
  local lines = {}
  for _, row in ipairs(rows or {}) do
    lines[row] = "" -- Keep requested rows past EOF addressable.
  end
  local offset, row = 0, 1
  local parts = {}
  while offset < stat.size do
    local chunk = assert(uv.fs_read(fd, math.min(65536, stat.size - offset), offset))
    if #chunk == 0 then
      break
    end
    offset = offset + #chunk
    local start = 1
    while start <= #chunk do
      local nl = chunk:find("\n", start, true)
      if not rows or lines[row] then
        local part = chunk:sub(start, nl and nl - 1 or -1)
        if not nl then
          parts[#parts + 1] = part
        else
          if #parts > 0 then
            parts[#parts + 1] = part
            part = table.concat(parts)
            parts = {}
          end
          lines[row] = part:gsub("\r$", "")
        end
      end
      if not nl then
        break
      end
      if rows and row == rows[#rows] then
        return lines
      end
      row, start = row + 1, nl + 1
    end
  end
  if not rows or lines[row] then
    lines[row] = table.concat(parts):gsub("\r$", "")
  end
  return lines
end

-- A file can change between stat and open. Use nonblocking mode on POSIX
-- and check the actual descriptor again in file_lines.
local read_flags = uv.constants.O_NONBLOCK and require("bit").bor(uv.constants.O_RDONLY, uv.constants.O_NONBLOCK) or "r"

--- Gets lines from a file or buffer
---@param opts {path?:string, buf?: number, rows?: number[]}
---@return table<number, string>?
function M.get_lines(opts)
  local rows
  if opts.rows then
    if #opts.rows == 0 then
      return {}
    end
    local seen = {}
    for _, row in ipairs(opts.rows) do
      seen[row] = true
    end
    rows = vim.tbl_keys(seen)
    table.sort(rows)
  end

  local path = opts.path
  local buf = opts.buf
  if buf and vim.api.nvim_buf_is_valid(buf) then
    if not vim.api.nvim_buf_is_loaded(buf) then
      path = vim.api.nvim_buf_get_name(buf)
      if Path.is_uri(path) then
        vim.fn.bufload(buf)
      end
    end
    if vim.api.nvim_buf_is_loaded(buf) then
      if rows then
        return buffer_lines(buf, rows)
      end
      return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    end
  end
  if not path or path == "" then
    return
  end

  if Path.special(path) then
    return
  end
  local fd = uv.fs_open(path, read_flags, 438)
  if not fd then
    return
  end
  -- Close on short reads, early returns and errors alike.
  local ok, lines = pcall(file_lines, fd, rows)
  local closed, close_err = uv.fs_close(fd)
  if not ok then
    error(lines, 0)
  end
  assert(closed, close_err)
  return lines
end

--- Creates a weak reference to an object.
--- Calling the returned function will return the object if it has not been garbage collected.
---@generic T: table
---@param obj T
---@return fun():T?
function M.weak(obj)
  local weak = setmetatable({ obj }, { __mode = "v" })
  return function()
    return weak[1]
  end
end

return M
