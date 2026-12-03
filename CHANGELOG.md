# Changelog

All notable changes to nvim-sybase are documented here.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
Versions follow [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

---

## [0.2.2] - 2026-12-02

### Fixed

- **Duplicate connection in the DBUI drawer (issue #9)** — `vim-dadbod-ui`
  already lists its own `connections.json`; nvim-sybase was also copying those
  entries into `g:dbs`, so every saved connection appeared twice. DBUI entries
  are now read only for this plugin's own pickers and are never published to
  `g:dbs`. `:SybaseObjects` resolves names through the merged registry, so
  DBUI-only connections remain reachable. The Lua registry still wins on a
  name conflict.

### Changed

- **README and `:help sybase`** — installation no longer claims to wait on a
  pull request, the private-path "local development" section is generalised,
  and the connection docs cover both the vim-dadbod-ui file and the Lua
  registry, including the URL shape from vim-dadbod. A new Keymaps section
  suggests a `<leader>D` group because LazyVim already uses `<leader>d` for
  Debug/DAP, and the LazyVim notes show how to route DBUI notifications
  through `vim.notify`.
- **Completion toggle hint** — the toggle notice and which-key label now name
  whichever of `<leader>Dc` (documented) or `<leader>qc` (older suggestion) you
  actually mapped; the notice shows no key when neither exists.

---

## [0.2.1] - 2026-12-02

### Fixed

- **`^M` in `SybaseSource` output (async path)** — `vim.system` with `text = true`
  returns `\r\n` on Windows. The stdout and stderr splits in `adapter.lua` now
  normalise CRLF to `\n` before splitting, so `\r` never reaches `_decode`.
  `decode_source` also strips trailing `\r` from every body line it accumulates,
  covering any `\r` that survives inside a chunk from `sp_helptext`.
- **`DB: no adapter for sybase` when opening DBUI** — when nvim-sybase is
  lazy-loaded via a keymap, the Sybase adapter autoload file is not on the
  runtimepath when vim-dadbod-ui starts. The recommended lazy.nvim spec now
  includes `DBUI` and `DBUIToggle` in `cmd` so the plugin loads before
  DBUI tries to resolve a `sybase://` URL.

---

## [0.2.0] - 2026-12-02

### Added

- **DBUI connection source** — `SybaseSource` and `SybaseObjects` now read
  connections from vim-dadbod-ui's `connections.json` automatically. Any
  connection added via `:DBUI` (the "Add connection" prompt) is immediately
  available without a separate `db-connections.lua` file. The Lua registry
  still takes precedence when both sources define the same connection name.
  The DBUI file location is resolved from `g:db_ui_save_location` with a
  fallback to `stdpath('data')/db_ui/connections.json`.

---

## [0.1.1] - 2026-12-02

### Fixed

- **Rename `DBObjects` → `SybaseObjects`** — the object browser command now
  uses the same `Sybase` prefix as `SybaseSource` and `SybaseCancel`.
  Users must update any keymaps or scripts that called `:DBObjects`.
- **`^M` characters in `SybaseSource` output on Windows** — `isql` on Windows
  produces CRLF line endings. `strip_cr()` is now applied at the entry of both
  `clean_result` and `join_chunks`, removing `\r` before any further processing
  regardless of `source_mode`.
- **Commands fail when invoked from a buffer without a connection** —
  `SybaseSource` and `SybaseObjects` now call `connections.load()` before
  reading the registry. This fixes the case where the plugin was loaded via a
  lazy keymap trigger and no DBUI `BufEnter` had fired yet, causing both
  commands to report no connections even when `db-connections.lua` was present.
- **Result buffer display on Windows** — a `BufReadPost *.dbout` autocmd strips
  any remaining `\r` from the result buffer and applies clean display options
  (`nonumber`, `norelativenumber`, `nowrap`, `nolist`) to the result window.

### Breaking changes

- `:DBObjects` is removed. Use `:SybaseObjects` instead.

---

## [0.1.0] - 2026-12-02

### Added

- Sybase ASE adapter for [vim-dadbod](https://github.com/tpope/vim-dadbod):
  connection URLs (`sybase://`), `isql` argv, `tables()`, `complete_database()`,
  `with_database()`, `confirm_database()`, `objects()`, `source()`.
- `:SybaseObjects` — object browser (tables, views, procedures, functions,
  triggers) with database-scope switching and procedure source save dialog.
- `:SybaseSource` — cancellable async wizard: connection → database → object →
  DDL, opened as a tracked query buffer and offered for save.
- `:DBCompletionToggle` / `:DBCompletionRefresh` — schema completion gate.
- `:SybaseCancel` — cancel the current pending wizard operation.
- `sybase.show_result()` — recall the last dadbod query result from any window.
- Database context in the status line via `sybase.context_label()` /
  `sybase.context_conflict()`.
- Query draft registry: closed query buffers are restored with their connection
  binding and text intact.
- Trusted Lua connection registry loaded from `stdpath('config')/db-connections.lua`
  or `$NVIM_DB_CONNECTIONS`.
- Full test suite: 23 suites, 605 assertions, runs against Neovim 0.10.0 and
  0.12.1 in CI.

[0.2.2]: https://github.com/aogallo/nvim-sybase/compare/v0.2.1...v0.2.2
[0.2.1]: https://github.com/aogallo/nvim-sybase/compare/v0.2.0...v0.2.1
[0.2.0]: https://github.com/aogallo/nvim-sybase/compare/v0.1.1...v0.2.0
[0.1.1]: https://github.com/aogallo/nvim-sybase/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/aogallo/nvim-sybase/releases/tag/v0.1.0
