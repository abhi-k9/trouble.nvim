local Diagnostics = require("trouble.sources.diagnostics")

return {
  -- DiagnosticChanged reads published results through get(). Only opening
  -- the view or explicitly refreshing it should ask the LSP for more results.
  get = Diagnostics.get,
  request_refresh = function()
    vim.lsp.buf.workspace_diagnostics()
  end,
}
