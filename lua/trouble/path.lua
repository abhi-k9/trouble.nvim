-- Result names are data, even when they contain shell variables or patterns.
-- Keep the same key from collection through grouping, preview and navigation.
local M = {}
local api = vim.api
local windows = vim.fn.has("win32") == 1
local literal = { plain = true, expand_env = false } -- 0.13 and 0.12 respectively

-- The 0.12 decoder drops a leading slash from a file URI with a host.
-- Preserve the UNC authority for both item identity and buffer creation.
local function legacy_filename(uri)
  local name = vim.uri_to_fname(uri)
  local host = uri:match("^file://([^/]+)")
  if host then
    return host == "localhost" and name:sub(#host + 2) or "/" .. name
  end
  return name
end

M.uri = vim.uri
  or {
    from_buf = vim.uri_from_bufnr,
    to_buf = function(uri)
      return vim.fn.bufadd(legacy_filename(uri))
    end,
    to_fname = legacy_filename,
  }

function M.is_uri(name)
  return name:match("^%a[%w.+-]+://") ~= nil
end

local function absolute(name)
  return name:sub(1, 1) == "/" or (windows and name:match("^%a:"))
end

-- Only a complete '..' component needs the filesystem. Resolve through the
-- last such parent, leaving subsequent aliases and even a missing leaf alone.
-- If the prefix is inaccessible, never guess by cancelling path components.
local function clean(name)
  if name:find("/..", 1, true) then
    local parent, tail = (name .. "/"):match("^(.*/%.%.)(/.*)$")
    if parent then
      local resolved = vim.uv.fs_realpath(parent)
      if not resolved then
        return name
      end
      name = resolved:gsub("/$", "") .. tail:sub(1, -2)
      if name == "" then
        return "/"
      end
    end
  end
  if windows or name:find("//", 1, true) or name:find("/.", 1, true) or name:sub(-1) == "/" then
    return vim.fs.normalize(name, literal)
  end
  return name
end

---@param name string
---@param cwd? string
---@return string filename, string? absolute_path
function M.resolve(name, cwd)
  if name:sub(1, 6) == "file:/" then
    name = M.uri.to_fname(name)
  elseif M.is_uri(name) or name == "" then
    return name
  end
  if windows then
    name = name:gsub("\\", "/")
  end
  if not absolute(name) then
    if not cwd or cwd == "" then
      -- Some pickers expose a relative filename to custom formatters. Bind
      -- its target now, before a different tab or :lcd changes the base.
      return name, clean(vim.fn.getcwd() .. "/" .. name)
    end
    if windows then
      cwd = cwd:gsub("\\", "/")
    end
    if not absolute(cwd) then
      cwd = vim.fn.getcwd() .. "/" .. cwd
    end
    name = cwd .. "/" .. name
  end
  return clean(name)
end

---@param item trouble.Item
function M.key(item)
  return rawget(item, "_path") or item.filename
end

-- A valid provider buffer wins, including a renamed file with unsaved work.
-- Never pass the display label of a wiped anonymous buffer to bufadd().
function M.buffer(item)
  local buf = item.buf
  if buf and buf > 0 and api.nvim_buf_is_valid(buf) then
    return buf
  end
end

-- Called once per batch of path-only reads, or on an explicit scratch
-- preview. bufnr(string) would interpret names like [ab].lua as patterns.
function M.loaded()
  local ret = {}
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(buf) then
      local name = api.nvim_buf_get_name(buf)
      if name ~= "" then
        ret[M.resolve(name)] = buf
      end
    end
  end
  return ret
end

-- Stat follows symlinks. A missing file is a valid jump target and a URI
-- may have a BufReadCmd handler, but opening a pipe can block the editor.
---@param name string
---@return string? kind
function M.special(name)
  if name ~= "" and not M.is_uri(name) then
    local stat = vim.uv.fs_stat(name)
    if stat and stat.type ~= "file" then
      return stat.type
    end
  end
end

---@param item trouble.Item
---@return number?, string?
function M.load(item)
  local buf = M.buffer(item)
  local name = M.key(item)
  if not buf then
    if rawget(item, "_unnamed") or not name or name == "" then
      return nil, "The result buffer was wiped"
    end
    local ok, id = pcall(vim.fn.bufadd, name)
    if not ok or id <= 0 then
      return nil, "Could not open " .. name
    end
    buf = id
  end
  if not api.nvim_buf_is_loaded(buf) then
    local kind = M.special(api.nvim_buf_get_name(buf))
    if kind then
      return nil, "Cannot jump to a " .. kind
    end
    if not pcall(vim.fn.bufload, buf) or not api.nvim_buf_is_loaded(buf) then
      return nil, "Could not load " .. name
    end
  end
  item.buf = buf
  return buf
end

return M
