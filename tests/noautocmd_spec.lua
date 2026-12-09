local Util = require("trouble.util")

describe("noautocmd", function()
  local original, autocmd, calls
  local function fire()
    vim.api.nvim_exec_autocmds("User", { pattern = "TroubleNoautocmdTest" })
  end

  before_each(function()
    -- Start from an existing user preference to catch helpers that restore
    -- eventignore to an empty string when the callback returns.
    original = vim.o.eventignore
    vim.o.eventignore = "BufEnter,WinEnter"
    calls = 0
    autocmd = vim.api.nvim_create_autocmd("User", {
      pattern = "TroubleNoautocmdTest",
      callback = function()
        calls = calls + 1
      end,
    })
  end)

  after_each(function()
    vim.o.eventignore = original
    vim.api.nvim_del_autocmd(autocmd)
  end)

  it("keeps events suppressed until the outer callback returns", function()
    Util.noautocmd(function()
      Util.noautocmd(fire)
      fire()
    end)
    assert.equals(0, calls)
    assert.equals("BufEnter,WinEnter", vim.o.eventignore)
    fire()
    assert.equals(1, calls)
  end)

  it("restores events and propagates the original error after nested callbacks fail", function()
    local failure = {}
    local ok, err = pcall(Util.noautocmd, function()
      Util.noautocmd(function()
        fire()
        error(failure)
      end)
    end)
    assert.is_false(ok)
    assert.is_true(rawequal(failure, err))
    assert.equals(0, calls)
    assert.equals("BufEnter,WinEnter", vim.o.eventignore)
    fire()
    assert.equals(1, calls)
  end)
end)
