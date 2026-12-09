-- Older mappings require this path and call a provider action. Forward those
-- lookups to the current Telescope source and show the migration message once.
local T = require("trouble.sources.telescope")

return setmetatable({}, {
  __index = function(_, k)
    require("trouble.util").warn(
      ([[
`%s()` is deprecated
```lua
-- Use this:
require("trouble.sources.telescope").open()

-- Instead of:
require("trouble.providers.telescope").%s()
]]):format(k, k),
      { once = true }
    )
    return T.open
  end,
})
