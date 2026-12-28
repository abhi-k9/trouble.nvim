# Developing Trouble

## Run the checkout

From a shell, clone the fork and start Neovim with the checkout on its runtime path.
This loads the code you edit here, even if you have another copy of Trouble installed.

```sh
git clone https://github.com/abhi-k9/trouble.nvim.git
cd trouble.nvim
nvim --clean --cmd 'lua vim.opt.runtimepath:prepend(vim.fn.getcwd())' \
  -c 'lua require("trouble").setup({})'
```

Try a quickfix list built from the checkout itself. Run these two commands inside Neovim.

```vim
:vimgrep /function/j lua/trouble/command.lua
:Trouble qflist focus=true
```

The panel groups matches under a file heading. Press `<CR>` on a match to jump
to that line, or on the heading to fold its matches. Restart the same Neovim
command after editing Lua so the next run loads your changes.

## Follow one result through the code

1. **Resolve the command.** Setup registers `:Trouble`. The command module
   separates the mode and action from options such as `focus=true`, then calls
   the same `open` function available to Lua callers. The API reuses a matching
   view or creates one with the resolved mode options.
   [Command](lua/trouble/command.lua) · [Configuration](lua/trouble/config/init.lua) · [API](lua/trouble/api.lua)
2. **Fetch the matches.** The `qflist` mode names `qf.qflist` as its source.
   The source registry resolves that name to `get.qflist` in the quickfix module.
   Its getter reads Neovim's list, wraps valid entries in Trouble items and passes
   them to the section's callback. Each item carries a jump position and its
   original provider data. Rows start at one and byte columns start at zero.
   Quickfix `vcol=1` entries use one-based screen cells. The quickfix source
   converts both endpoints, then resolves the original entry again against
   the preview or jump buffer. Compare with `:cc` and `:ll` using
   [the column tests](tests/quickfix_columns_spec.lua).
   [Source registry](lua/trouble/sources/init.lua) · [Quickfix source](lua/trouble/sources/qf.lua) · [Item](lua/trouble/item.lua)
3. **Build the tree.** A section filters and sorts its items, then groups them
   according to the mode. In this example each filename becomes a parent node.
   The section keeps the full filtered list even when `max_items` limits the
   display. Sources can answer asynchronously, so the section checks that a
   reply still belongs to the current refresh before replacing the tree.
   [Section](lua/trouble/view/section.lua) · [Tree](lua/trouble/tree.lua)
4. **Render and jump.** The renderer formats visible nodes and records which
   node belongs to each buffer row. Pressing `<CR>` looks up that row. The
   `jump` action folds a group or sends a result's position to the editor window.
   [Renderer](lua/trouble/view/render.lua) · [Actions](lua/trouble/config/actions.lua) · [View](lua/trouble/view/init.lua)

When adding a counted action, read `ctx.count1`. Neovim can reset
`vim.v.count1` before a scheduled callback runs, even on a rendered panel.
The API captures it before opening the view and panel mappings capture it
in `View:action`. Resolve the item after the wait so queued movements compose.
Each opening owns its first-render promise. A callback checks that promise,
the window and the active tab before acting. Run
`./scripts/test tests/action_counts_spec.lua` for the keyboard cases.

## Keep a result attached to its file

Pass the source's filename, picker `cwd` and buffer number to
[`Item.new`](lua/trouble/item.lua) when available. Use
[`Path.key(item)`](lua/trouble/path.lua) to compare targets or read a file.
It captures the base of a relative filename before the working directory
changes. Avoid expanding environment variables or passing a result to
`bufnr(string)`, which treats brackets as a pattern.

An ordinary alias keeps its spelling. For `alias/../src/main.lua` the
filesystem must follow `alias` before stepping up. Resolve only through
that parent so the leaf can still be a symlink or a new file. Run
`./scripts/test tests/literal_paths_spec.lua` to exercise both paths,
buffer removal, unsaved text and failed jumps.

## Refreshes, caches and cancellation

A panel owns one section per source. Each refresh gets a generation number.
Starting another refresh, closing the view or reaching the two-second
deadline retires that generation. A late callback cannot replace the tree.
If a source writes to a shared cache, check `ctx.is_current()` before doing
so. A section checks the callback only after the source has done its work.

| Owner | Reuse and invalidation |
| --- | --- |
| [Diagnostics](lua/trouble/sources/diagnostics.lua) | Buffer edits published through `DiagnosticChanged`, file renames and buffer removal invalidate the affected severity buckets and the combined workspace order. |
| [LSP](lua/trouble/sources/lsp.lua) | Symbols belong to a buffer snapshot. Check its identity, changedtick and request before caching a reply. Location queries include position and options. Edits, renames and client changes invalidate cached locations. A failed client leaves its successful peers visible and the next refresh retries the request. |
| [Pickers](lua/trouble/picker.lua) | Each tab owns separate Telescope, Snacks and fzf-lua results. Capture the owning tab before closing a picker and discard superseded opens. |
| [Section](lua/trouble/view/section.lua) | Keep the full filtered list. Build a limited tree for display. Local deletion creates a new list so other views and the provider keep their results. |
| [Renderer](lua/trouble/view/render.lua) | Each renderer owns its formatted segments. Weak item keys allow discarded results to be collected. Copy formatter output before applying template highlights. |
| [View](lua/trouble/view/init.lua) | The tab owns its panels and resume history. A delayed preview belongs to the focused panel and selected item. Cancel it on leave, close or disable. |

For a new asynchronous source, deliver one final list per request. Call `cb({})` when the request fails or
returns no results. If several clients contribute to one query, settle each
client's request even when it declines to send. To test this without a server,
see [LSP result tests](tests/lsp_results_spec.lua).

## Choose where to make a change

| If you want to change… | Start here |
| --- | --- |
| What a source collects | Find its getter in [sources/](lua/trouble/sources). For a new source, put a module on the runtime path under `lua/trouble/sources/`. Give it a mode in `config.modes` and a `get(cb, ctx)` that calls `cb(items)`, including `cb({})` for an empty result. |
| Which results appear or how they are ordered | Start with the mode's `filter`, `sort` and `groups`. Their shorthand forms are expanded in [spec.lua](lua/trouble/spec.lua). See the [filter examples](docs/filter.md). |
| How a row looks | Start with the mode's `format` string. [format.lua](lua/trouble/format.lua) resolves its fields into text and highlight groups. [view/text.lua](lua/trouble/view/text.lua) writes the text and applies highlights. |
| What a key does | Find the key in [the defaults](lua/trouble/config/init.lua), then follow its action name into [actions.lua](lua/trouble/config/actions.lua). |

## Run the tests

Run the scripts from the repository root with Git and Neovim 0.12 or
0.13. The first test run fetches pinned revisions of MiniTest, Luassert
and Say into `.tests/deps/`. The documentation generator fetches lazy.nvim
separately. A failed download leaves the previous cache intact.
After the first run, set `LAZY_OFFLINE=1` to require the cached versions.

```sh
./scripts/test tests/parser_spec.lua
./scripts/test
```

For changes involving asynchronous results, follow the test that holds source
callbacks and delivers replies in either order. [View opening tests](tests/view_open_spec.lua)
For filetype filters, run `./scripts/test tests/filter_spec.lua`. Cover both
a live buffer with an overridden filetype and the same result after a wipe.

For changes spanning the public API, use the headless tests that exercise a
complete workflow, such as hiding and resuming a quickfix list. [Result workflow tests](tests/result_workflows_spec.lua)

## Update the user documentation

Edit user-facing API descriptions beside their functions in `api.lua` and
`config/actions.lua`. Run `./scripts/docs` to regenerate the marked configuration,
mode, API and color blocks in the README, then review `git diff`. The generator
reads those descriptions and the registered modes directly from the checkout.
The `doc/` directory contains the Vim help rendered by panvimdoc. Install
Pandoc and clone [panvimdoc](https://github.com/kdheepak/panvimdoc) next to
the checkout. From the Trouble repository root, run
`PANVIMDOC=../panvimdoc/panvimdoc.sh ./scripts/help`. Review all three
generated files and check `:help trouble.nvim.txt` in Neovim.

## Fork verification

[CI](.github/workflows/ci.yml) runs on pull requests, pushes to `main` and
manual dispatch. CI stages the same pinned sources and sets
`LAZY_OFFLINE=1`. Keep the revisions in `tests/minit.lua` and the CI
preparation step in sync. The 0.13.0 job regenerates the README and all
three help files with pinned panvimdoc. Include changed files in the PR.
Run `stylua --check lua tests` and `actionlint` from the repository root.

Use a scoped title with a lowercase subject, for example
`fix(view): preserve the selected result`. The title check has read access.
After it completes, a separate default-branch job checks the live repository
ID, branch and commit before setting the size label. It never loads PR code
or artifacts. The verification jobs cannot publish releases or push edits.
