local Window = require("trouble.view.window")

describe("split size", function()
  local window, second
  after_each(function()
    if second then
      second:close()
      second = nil
    end
    if window then
      window:close()
      if window.buf and vim.api.nvim_buf_is_valid(window.buf) then
        vim.api.nvim_buf_delete(window.buf, { force = true })
      end
    end
  end)

  for _, position in ipairs({ "left", "right", "top", "bottom" }) do
    local vertical = position == "left" or position == "right"
    for _, case in ipairs({
      { name = "numeric", size = 5, expected = 5 },
      { name = "table", size = { width = 11, height = 4 }, expected = vertical and 11 or 4 },
      {
        name = "fractional table",
        size = { width = 0.25, height = 0.2 },
        expected = math.floor(vertical and vim.o.columns * 0.25 or vim.o.lines * 0.2),
      },
    }) do
      it("uses the requested " .. case.name .. " size on the " .. position, function()
        window = Window.new({ position = position, size = case.size })
        window:open()
        local measure = vertical and vim.api.nvim_win_get_width or vim.api.nvim_win_get_height
        assert.equals(case.expected, measure(window.win))
      end)
    end
  end

  -- Opening a second split can redistribute the first one's space. Measure
  -- both windows after the layout has been updated.
  for _, position in ipairs({ "bottom", "right" }) do
    it("keeps both " .. position .. " panels at their requested size", function()
      local measure = position == "bottom" and vim.api.nvim_win_get_height or vim.api.nvim_win_get_width
      window = Window.new({ position = position, size = 4 })
      window:open()
      second = Window.new({ position = position, size = 5 })
      second:open()
      assert.equals(4, measure(window.win))
      assert.equals(5, measure(second.win))
    end)
  end
end)
