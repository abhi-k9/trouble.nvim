# Filter

## Examples

Add the following mode to your Trouble setup options, then run
`:Trouble my_diagnostics` from a Lua buffer. A table filter requires every
field to match. Here `buf = 0` selects the editor buffer by filename or
buffer ID, so unnamed buffers work too. The `ft = 'lua'` condition matches
its filetype. Diagnostics of every severity are included.

```lua
{
  modes = {
    my_diagnostics = {
      mode = 'diagnostics',
      filter = { buf = 0, ft = 'lua' },
    },
  },
}
```

A filter may be a function that takes `items` as parameter.
The following filter keeps items with severity `HINT`
```lua
{
  modes = {
    my_diagnostics = {
      mode = 'diagnostics',
      filter = function(items)
        return vim.tbl_filter(function(item)
          return item.severity == vim.diagnostic.severity.HINT
        end, items)
      end,
    },
  },
}
```

## Advanced examples

### The `not` filter

The `not` negates filter results.
The following filter **removes** diagnostics with severity `INFO`
```lua
{
  modes = {
    my_diagnostics = {
      mode = 'diagnostics',
      filter = {
        ['not'] = { severity = vim.diagnostic.severity.INFO },
      },
    },
  },
}
```

### The `any` filter

The `any` filter provides logical disjunction.
Keep diagnostics for the current buffer and errors under the current working
directory. `vim.fs.relpath` checks path boundaries, so a project named `app`
does not include a sibling directory named `app-old`.

```lua
{
  modes = {
    my_diagnostics = {
      mode = 'diagnostics',
      filter = {
        any = {
          buf = 0,
          {
            severity = vim.diagnostic.severity.ERROR,
            function(item)
              return vim.fs.relpath(vim.fn.getcwd(), item.filename) ~= nil
            end,
          },
        },
      },
    },
  },
}
```

## Item attributes

Item attributes are documented in `lua/trouble/item.lua`

|     Name     |            Type            |                    Description                     |
| ------------ | -------------------------- | -------------------------------------------------- |
| **any**      | Logical `or`               | Filter result disjunction                          |
| **basename** | `string`                   | File name.                                         |
| **buf**      | `number`                   | Buffer id.                                         |
| **dirname**  | `string`                   | Directory path.                                    |
| **filename** | `string`                   | Full file path.                                    |
| **ft**       | `string` or `string[]`     | File types.                                        |
| **kind**     | `string`                   | Symbol kind. See `:h symbol`.                      |
| **not**      | Logical `not`              | Filter result negation.                            |
| **pos**      | `{[1]:number, [2]:number}` | Item position.                                     |
| **severity** | `number`                   | Diagnostic severity. See `:h diagnostic-severity`. |
| **source**   | `string`                   | Item source.                                       |
