local Config = require("trouble.config")
local Util = require("trouble.util")

---@class trouble.Source
---@field highlights? table<string, string>
---@field config? trouble.Config
---@field setup? fun()
---@field request_refresh? fun() Called on open and explicit refresh
---@field get trouble.Source.get|table<string, trouble.Source.get>
---@field preview? fun(item:trouble.Item, ctx:trouble.Preview)

-- Asynchronous sources can check is_current before doing expensive work or
-- publishing shared cache entries after the requesting section has moved on.
---@alias trouble.Source.ctx {main: trouble.Main, opts:trouble.Mode, sort?:trouble.Sort[], is_current?:fun():boolean}
---@alias trouble.Source.Callback fun(items:trouble.Item[], sorted?:boolean)
---@alias trouble.Source.get fun(cb:trouble.Source.Callback, ctx:trouble.Source.ctx)

local M = {}
---@type table<string, trouble.Source>
M.sources = {}

---@param name string
---@param source? trouble.Source
function M.register(name, source)
  if M.sources[name] then
    error("source already registered: " .. name)
  end
  source = source or require("trouble.sources." .. name)
  if source then
    if source.setup then
      source.setup()
    end
    require("trouble.config.highlights").source(name, source.highlights)
    if source.config then
      Config.defaults(source.config)
    end
  end
  M.sources[name] = source
  return source
end

-- A dotted name such as qf.loclist selects a getter from the qf module.
-- Return the module too so callers can use its preview or refresh hooks.
---@param source string
function M.get(source)
  local parent, child = source:match("^(.-)%.(.*)$")
  source = parent or source
  local s = M.sources[source] or M.register(source)
  if child and type(s.get) ~= "table" then
    error("source does not support sub-sources: " .. source)
  elseif child and type(s.get[child]) ~= "function" then
    error("source does not support sub-source: " .. source .. "." .. child)
  end
  return (child and s.get[child] or s.get), s
end

-- Search the whole runtime path so other plugins can contribute sources.
-- A lazy-loaded plugin can extend the path between commands. Cache the
-- directory scan only while that path is unchanged and all sources loaded.
local scanned
function M.load()
  local path = vim.o.runtimepath
  if scanned == path then
    return
  end
  scanned = path
  local rtp = vim.api.nvim_get_runtime_file("lua/trouble/sources/*.lua", true)
  for _, file in ipairs(rtp) do
    local name = file:match("lua[/\\]trouble[/\\]sources[/\\](.*)%.lua")
    if name and name ~= "init" and not M.sources[name] then
      Util.try(function()
        M.register(name)
      end, { msg = "Error loading source: " .. name })
      if not M.sources[name] then
        scanned = nil
      end
    end
  end
end

return M
