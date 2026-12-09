---@class trouble: trouble.api
local M = {}

---@param opts? trouble.Config
function M.setup(opts)
  require("trouble.config").setup(opts)
end

-- Resolve public actions through the API on demand so requiring "trouble"
-- alone does not load the view or register its window callbacks.
return setmetatable(M, {
  __index = function(_, k)
    return require("trouble.api")[k]
  end,
})
