# Examples

Merge a mode into the `modes` table in your setup options. Run it by name,
for example `:Trouble preview_float`. Press `p` on a result to toggle its preview.

## Window Options

### Preview in a top-right float

![image](https://github.com/folke/trouble.nvim/assets/292349/f422b8fd-579e-427b-87d3-62daab85d2e0)

```lua
{
  modes = {
    preview_float = {
      mode = "diagnostics",
      preview = {
        type = "float",
        relative = "editor",
        border = "rounded",
        title = "Preview",
        title_pos = "center",
        position = { 0, -2 },
        size = { width = 0.3, height = 0.3 },
        zindex = 200,
      },
    },
  },
}
```

### Preview in a split to the right of the trouble list

![image](https://github.com/folke/trouble.nvim/assets/292349/adfa02df-b3dd-4c90-af3c-41683c0b5356)

```lua
{
  modes = {
    preview_split = {
      mode = "diagnostics",
      preview = {
        type = "split",
        relative = "win",
        position = "right",
        size = 0.3,
      },
    },
  },
}
```

### Group diagnostics by file

```lua
{
  icons = {
    indent = {
      middle = " ",
      last = " ",
      top = " ",
      ws = "│  ",
    },
  },
  modes = {
    diagnostics = {
      groups = {
        { "filename", format = "{file_icon} {basename:Title} {count}" },
      },
    },
  },
}
```

## Filtering

Run `:Trouble diagnostics filter.buf=0` for the current buffer. The
[filter guide](filter.md) shows how to combine this with project errors.

### Diagnostics Cascade

The following example shows how to create a new mode that
shows only the most severe diagnostics.

Once those are resolved, less severe diagnostics will be shown.

```lua
{
  modes = {
    cascade = {
      mode = "diagnostics", -- inherit from diagnostics mode
      filter = function(items)
        local severity = vim.diagnostic.severity.HINT
        for _, item in ipairs(items) do
          severity = math.min(severity, item.severity)
        end
        return vim.tbl_filter(function(item)
          return item.severity == severity
        end, items)
      end,
    },
  },
}
```

## Open quickfix results after a search

This hook applies to `:grep` and `:vimgrep`. Normal `:copen` and window-local
location lists keep their native behavior. Clearing the group makes it safe
to source the configuration again.

```lua
vim.api.nvim_create_autocmd("QuickFixCmdPost", {
  group = vim.api.nvim_create_augroup("OpenSearchResults", { clear = true }),
  pattern = { "grep", "vimgrep" },
  callback = function()
    vim.cmd("Trouble qflist open")
  end,
})
```

## Resume a result list

Use `:Trouble resume` to reopen the last closed Trouble panel in the current tab.
It restores the items, filters, folds, and cursor position. To jump to a result
and hide the panel, add this mapping to your Trouble setup options (the
`opts` table in lazy.nvim).

```lua
{
  keys = { ["<leader>h"] = "jump_hide" },
}
```

With the cursor on a result in Trouble, press `<leader>h` to visit it. If the
view has `auto_open` enabled, hiding it also pauses automatic opening until
you resume it. In Lua, call `require("trouble").resume()`.

## Pull workspace diagnostics

Use `:Trouble workspace_diagnostics` with a language server attached to the current buffer
that supports workspace diagnostic pulls.
The panel opens even when empty. It shows diagnostics already known to Neovim
and updates as the server publishes results. Press `r` inside the panel to
request another pull. To inspect diagnostics already reported by a linter or
language server, use `:Trouble diagnostics`.
