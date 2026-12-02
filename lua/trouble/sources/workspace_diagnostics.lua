local Diagnostics = require("trouble.sources.diagnostics")

return {
  -- Read the shared diagnostic cache on DiagnosticChanged. Issuing the LSP
  -- pull separately keeps a published result from triggering another request.
  get = Diagnostics.get,
  request_refresh = function()
    if vim.lsp.buf.workspace_diagnostics then
      vim.lsp.buf.workspace_diagnostics()
    else
      require("trouble.util").warn("Workspace diagnostic pulls require Neovim 0.12+", { once = true })
    end
  end,
}
