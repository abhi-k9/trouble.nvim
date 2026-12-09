local Diagnostics = require("trouble.sources.diagnostics")

return {
  -- DiagnosticChanged reads published results through get(). Only opening
  -- the view or explicitly refreshing it should ask the LSP for more results.
  get = Diagnostics.get,
  request_refresh = function()
    if vim.lsp.buf.workspace_diagnostics then
      vim.lsp.buf.workspace_diagnostics()
    else
      require("trouble.util").warn("Workspace diagnostic pulls require Neovim 0.12+", { once = true })
    end
  end,
}
