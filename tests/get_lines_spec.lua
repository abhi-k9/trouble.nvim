local Util = require("trouble.util")
local uv = vim.uv or vim.loop

describe("get_lines file descriptor ownership", function()
  local open, stat, read, close = uv.fs_open, uv.fs_fstat, uv.fs_read, uv.fs_close
  local closes
  -- Stub the four filesystem calls so stat and read failures can be forced
  -- independently and every close can be attributed to this fixture.
  before_each(function()
    closes = 0
    uv.fs_open = function()
      return 42
    end
    uv.fs_fstat = function()
      return { type = "file", size = 6 }
    end
    uv.fs_read = function()
      return "a\r\nb\r\n"
    end
    uv.fs_close = function(fd)
      assert.equals(42, fd)
      closes = closes + 1
      return true
    end
  end)
  after_each(function()
    uv.fs_open, uv.fs_fstat, uv.fs_read, uv.fs_close = open, stat, read, close
  end)

  local function lines()
    return Util.get_lines({ path = "fixture", rows = { 2 } })
  end

  it("closes a file after reading selected rows", function()
    assert.same({ [2] = "b" }, lines())
    assert.equals(1, closes)
  end)

  it("closes a directory without reading it", function()
    uv.fs_fstat = function()
      return { type = "directory" }
    end
    uv.fs_read = function()
      error("unexpected directory read")
    end
    assert.is_nil(lines())
    assert.equals(1, closes)
  end)

  for _, op in ipairs({ "fs_fstat", "fs_read" }) do
    it("closes the descriptor when " .. op .. " fails", function()
      uv[op] = function()
        return nil, "EIO"
      end
      assert.has_error(lines, "EIO")
      assert.equals(1, closes)
    end)
  end
end)
