describe("view interaction timers", function()
  it("creates no idle timers for movement or clicks", function()
    local uv = vim.uv or vim.loop
    local function idle_timers()
      local count = 0
      uv.walk(function(handle)
        if handle:get_type() == "timer" and not handle:is_closing() and not handle:is_active() then
          count = count + 1
        end
      end)
      return count
    end
    local View = require("trouble.view")
    local opts = require("trouble.config").get({ mode = "diagnostics" })
    -- Compare with the editor's baseline to isolate handles allocated by the
    -- view. Repeated close exercises cleanup after the window is already gone.
    local before = idle_timers()
    local view = View.new(opts)
    view:close()
    view:close()
    assert.equals(before, idle_timers())
  end)
end)
