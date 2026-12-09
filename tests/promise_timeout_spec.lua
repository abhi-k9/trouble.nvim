local Promise = require("trouble.promise")
local uv = vim.uv or vim.loop

local function timers()
  local handles = {}
  uv.walk(function(handle)
    if handle:get_type() == "timer" then
      handles[handle] = true
    end
  end)
  return handles
end

describe("promise deadlines", function()
  for _, outcome in ipairs({ "resolve", "reject" }) do
    it("releases the deadline when the source calls " .. outcome, function()
      local source = Promise.new(function() end)
      -- Neovim owns other timers. Identify this wrapper's handle by comparing
      -- snapshots and check that libuv eventually removes it.
      local before = timers()
      local wrapped = source:timeout(2000)
      local deadline
      for handle in pairs(timers()) do
        if not before[handle] then
          deadline = handle
        end
      end
      assert.is_truthy(deadline)
      assert.is_true(deadline:is_active())
      local value = {}
      local calls = {}
      wrapped:next(function(result)
        calls[#calls + 1] = { "resolve", result }
      end, function(reason)
        calls[#calls + 1] = { "reject", reason }
      end)
      source[outcome](value)
      assert.same({ { outcome, value } }, calls)
      assert.is_true(deadline:is_closing())
      assert(vim.wait(500, function()
        return not timers()[deadline]
      end))
    end)

    it("keeps the timeout rejection after a late " .. outcome, function()
      local source = Promise.new(function() end)
      local wrapped = source:timeout(0)
      local calls = {}
      wrapped:next(function()
        calls[#calls + 1] = "fulfilled"
      end, function(reason)
        calls[#calls + 1] = reason
      end)
      assert(vim.wait(500, function()
        return #calls > 0
      end))
      source[outcome]("late")
      assert.same({ "timeout" }, calls)
      assert.equals("rejected", wrapped.state)
      assert.equals("timeout", wrapped.value)
    end)
  end
end)
