local Config = require("trouble.config")
local Parser = require("trouble.config.parser")
local Util = require("trouble.util")

local M = {}

---@param prefix string
---@param line string
---@param col number
function M.complete(prefix, line, col)
  line = line:sub(1, col):match("Trouble%s*(.*)$") or ""
  local candidates = {} ---@type string[]
  -- Option values can contain Lua. Completion only needs to know that the
  -- assignment list has started. Evaluate it once when the user runs it.
  if line:find("=", 1, true) then
    vim.list_extend(candidates, M.complete_opts())
  else
    local parsed = M.parse(line)
    if not parsed.mode then
      vim.list_extend(candidates, Config.modes())
      candidates[#candidates + 1] = "resume"
    else
      if not parsed.action then
        vim.list_extend(candidates, M.actions())
      end
      vim.list_extend(candidates, M.complete_opts())
    end
  end
  candidates = vim.tbl_filter(function(x)
    return tostring(x):find(prefix, 1, true) == 1
  end, candidates)
  table.sort(candidates)
  return candidates
end

function M.complete_opts()
  local candidates = {} ---@type string[]
  -- Walk option maps to offer paths such as win.position=. List contents belong
  -- to a single option and are supplied as its value.
  local stack = { { k = "", t = Config.get() } }
  while #stack > 0 do
    local top = table.remove(stack)
    for k, v in pairs(top.t) do
      if type(k) == "number" then
        k = "[" .. k .. "]"
      elseif k:match("^[a-z_]+$") then
        k = "." .. k
      else
        k = ("[%q]"):format(k)
      end
      local kk = top.k .. k
      candidates[#candidates + 1] = kk:gsub("^%.", "") .. "="
      if type(v) == "table" and not vim.islist(v) then
        table.insert(stack, { k = kk, t = v })
      end
    end
  end
  vim.list_extend(candidates, {
    "new=true",
  })
  for _, w in ipairs({ "win", "preview" }) do
    local winopts = {
      "type=float",
      "type=split",
      "position=top",
      "position=bottom",
      "position=left",
      "position=right",
      "relative=editor",
      "relative=win",
    }
    vim.list_extend(
      candidates,
      vim.tbl_map(function(x)
        return w .. "." .. x
      end, winopts)
    )
  end
  return candidates
end

function M.actions()
  local builtins = require("trouble.config.actions")
  local actions = vim.tbl_keys(builtins)
  -- The API also implements close and refresh directly. Offer each public
  -- command once and skip internal functions and state such as last_mode.
  for name, fn in pairs(require("trouble.api")) do
    if type(fn) == "function" and name:sub(1, 1) ~= "_" and not rawget(builtins, name) then
      actions[#actions + 1] = name
    end
  end
  return actions
end

---@param input string
function M.parse(input)
  ---@type {mode: string, action: string, opts: trouble.Config, errors: string[], args: string[]}
  local ret = Parser.parse(input)
  local modes = Config.modes()
  local actions = M.actions()

  -- The parser handles assignments. Resolve the remaining words here, once
  -- source-defined modes and action names are available.
  for _, a in ipairs(ret.args) do
    if vim.tbl_contains(modes, a) then
      ret.mode = a
    elseif vim.tbl_contains(actions, a) then
      ret.action = a
    else
      table.insert(ret.errors, "Unknown argument: " .. a)
    end
  end

  return ret
end

function M.execute(input)
  if input.args:match("^%s*$") then
    ---@type {name: string, desc: string}[]
    local modes = vim.tbl_map(function(x)
      local m = Config.get(x)
      local desc = m.desc or x:gsub("^%l", string.upper)
      desc = Util.camel(desc, " ")
      return { name = x, desc = desc }
    end, Config.modes())

    vim.ui.select(modes, {
      prompt = "Select Trouble Mode:",
      format_item = function(x)
        return x.desc and (x.desc .. " (" .. x.name .. ")") or x.name
      end,
    }, function(mode)
      if mode then
        require("trouble").open({ mode = mode.name })
      end
    end)
  else
    local ret = M.parse(input.args)
    ret.action = ret.action or "open"
    ret.opts.mode = ret.opts.mode or ret.mode
    if #ret.errors > 0 then
      Util.error("Error parsing command:\n- input: `" .. input.args .. "`\nErrors:\n" .. table.concat(ret.errors, "\n"))
      return
    end
    require("trouble")[ret.action](ret.opts)
  end
end

return M
