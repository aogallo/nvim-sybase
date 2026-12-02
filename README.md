# nvim-sybase

`nvim-sybase` extracts the Sybase adapter and database modules from a personal Neovim configuration into a reusable plugin. It keeps the existing Dadbod protocol, connection registry, object browsing, result recall, completion gate and query-draft behaviour, and adds a cancellable database → object → DDL wizard.

Repository: [aogallo/nvim-sybase](https://github.com/aogallo/nvim-sybase).
The implementation is proposed in [PR #1](https://github.com/aogallo/nvim-sybase/pull/1);
the installation examples below apply once that PR is merged. Until then, use the local development option with the
implementation checkout. No release tag or merge is implied by local verification.

## Requirements

- Neovim **0.10.0** or newer. The test suite also runs on 0.12.1.
- [vim-dadbod](https://github.com/tpope/vim-dadbod) is mandatory. The plugin reports `E_DEPENDENCY` on setup or first action if Dadbod is missing; it does not crash editor startup.
- An ASE-compatible `isql` client on `PATH`, or an explicit client path. The first release supports **isql only**; legacy `sqsh` branches remain in the adapter for parity but are not a supported first-release client.
- A trusted Lua connection registry. See [Connections](#connections).

Optional integrations:

- [vim-dadbod-ui](https://github.com/kristijanhusak/vim-dadbod-ui) for the existing database UI workflow.
- [vim-dadbod-completion](https://github.com/kristijanhusak/vim-dadbod-completion) for schema completion.
- Any `vim.ui.select` implementation, such as [telescope.nvim](https://github.com/nvim-telescope/telescope.nvim) or [fzf-lua](https://github.com/ibhagwan/fzf-lua), for nicer pickers. The plugin has no direct picker dependency.
- [which-key.nvim](https://github.com/folke/which-key.nvim) and [blink.cmp](https://github.com/saghen/blink.cmp) are accepted optional consumers, never required at load time.

The plugin adds no default keymaps and does not require Neovim UI2 or a specific plugin manager.

### Adapter implementation boundary

`autoload/db/adapter/sybase.vim` is a required, minimal compatibility shim:
Dadbod discovers and invokes its existing autoload hooks. Adapter configuration,
argv, SQL, legacy source reconstruction and wizard framing/decoding live in the
internal `lua/sybase/dadbod.lua` module. Legacy Dadbod queries remain synchronous
through `db#systemlist`; wizard operations call the shared Lua preparation and
decoding directly around an asynchronous process. This is a Neovim plugin, not
a Vim-compatible or entirely Vimscript-free implementation. No setup is needed
for Dadbod to discover the adapter.

## Installation

Install from `aogallo/nvim-sybase` after the implementation reaches `main`.

### lazy.nvim

```lua
{
  'aogallo/nvim-sybase',
  main = 'sybase',
  dependencies = {
    'tpope/vim-dadbod',
    'kristijanhusak/vim-dadbod-ui',         -- optional
    'kristijanhusak/vim-dadbod-completion',  -- optional
  },
  -- Load on these commands so the Sybase adapter is registered before DBUI
  -- tries to resolve a sybase:// URL from its connection list.
  cmd = {
    'SybaseObjects',
    'SybaseSource',
    'SybaseCancel',
    'DBCompletionToggle',
    'DBCompletionRefresh',
    'DBUI',
    'DBUIToggle',
  },
  opts = {
    client = 'isql',
    timeout_ms = 30000,
  },
}
```

Adding `DBUI` and `DBUIToggle` to `cmd` ensures nvim-sybase loads before
vim-dadbod-ui opens its drawer, which registers the Sybase adapter on the
runtimepath and prevents the `DB: no adapter for sybase` error.

With `opts`, lazy.nvim calls `require('sybase').setup(opts)` for you. Remove `opts` if you prefer to call setup yourself.

### vim.pack

`vim.pack` is available only in Neovim builds that ship it; on 0.10 use lazy.nvim, packer.nvim or manual `runtimepath`.

```lua
vim.pack.add({
  'https://github.com/tpope/vim-dadbod',
  'https://github.com/aogallo/nvim-sybase',
})

require('sybase').setup { client = 'isql' }
```

### packer.nvim

```lua
use {
  'tpope/vim-dadbod',
}

use {
  'aogallo/nvim-sybase',
  requires = { 'tpope/vim-dadbod' },
  config = function()
    require('sybase').setup { client = 'isql' }
  end,
}
```

### Manual runtimepath

Clone the repository into a directory you choose:

```sh
git clone https://github.com/aogallo/nvim-sybase.git
```

Then add that checkout to your configuration:

```lua
vim.opt.runtimepath:prepend(vim.fn.expand('~/path/to/nvim-sybase'))
-- Also put your existing vim-dadbod checkout on the runtimepath.

vim.cmd 'runtime plugin/sybase.lua'
require('sybase').setup { client = 'isql' }
```

`plugin/sybase.lua` registers the commands. `require('sybase')` itself only loads the public facade: it does not read secrets, spawn a client, install keymaps or register commands.

### Local development

To test a working checkout before its PR is merged, use the manual runtimepath
configuration above with that checkout's actual path. With lazy.nvim, replace
`'aogallo/nvim-sybase'` with `dir = '~/dev/projects/nvim-sybase'` and keep
`main = 'sybase'`. Do not ask a manager to clone uncommitted working files.
The author's dotfiles temporarily use `NVIM_SYBASE_PATH` (default
`~/dev/projects/nvim-sybase`) until the implementation can be installed from `main`.

## Quick start

1. Create `db-connections.lua` under `stdpath('config')` (normally `~/.config/nvim`), or point `NVIM_DB_CONNECTIONS` to your existing registry file.
2. Install an ASE-compatible `isql`.
3. Configure the plugin once.

```lua
require('sybase').setup {
  client = 'isql',
  width = '32000',
  source_mode = 'catalog',
  timeout_ms = 30000,
}
```

On Windows, escape backslashes in a Lua string:

```lua
vim.g.db_sybase_client = 'c:\\sql65\\BINN\\ISQL.EXE'
```

The same value can be passed as `setup { client = 'c:\\sql65\\BINN\\ISQL.EXE' }`. A list such as `{ '/opt/sybase/bin/isql', '-v' }` means executable plus fixed arguments; it is never interpreted as a shell command.

## Connections

The trusted registry is a Lua file returning a table that maps a connection name to a `sybase://` URL:

```lua
-- ~/.config/nvim/db-connections.lua — keep this file private.
local user = assert(os.getenv('SYBASE_USER'), 'SYBASE_USER is required')
local password = assert(os.getenv('SYBASE_PASSWORD'), 'SYBASE_PASSWORD is required')
local host = os.getenv('SYBASE_HOST') or 'localhost'

return {
  ase_dev = ('sybase://%s:%s@%s:5000/master'):format(user, password, host),
}
```

The file is executable Lua. Load only a file you trust; a syntax error or non-table result produces one sanitized warning and no replacement credentials. The registry is reloaded when a `dbui` buffer is entered.

Passwords are passed to `isql` as `-P` arguments. Direct argv avoids shell interpolation, but the password can still be visible to local process inspection. Use operating-system isolation and short-lived credentials where that matters.

## Commands

| Command | Arguments | Purpose |
|---|---|---|
| `:SybaseObjects` | optional registry name | Browse objects. With no name, use the current buffer connection or pick a registry name. |
| `:SybaseSource` | none | Start the database → object → DDL wizard. |
| `:DBCompletionToggle` | none | Flip the completion gate. |
| `:DBCompletionRefresh` | none | Retry completion health for the current connection. |
| `:SybaseCancel` | none | Cancel the current pending wizard operation. No-op when nothing is pending. |

Existing commands are never overwritten. A conflict is reported as `E_COMMAND_CONFLICT` with a sanitized notice.

## Source wizard

`:SybaseSource` follows this flow:

1. Use the current buffer's Sybase connection when eligible; otherwise pick an eligible registry label.
2. Choose **Enter database name** first. Selecting **Select database** is explicit and performs database discovery only then.
3. Type or select a database, then confirm it asynchronously. An unconfirmed database never falls back silently to the login default.
4. Enter a bare or owner-qualified object name.
5. Retrieve DDL in one isolated `isql` session and open it as a new tracked query buffer. Returned text is data and is never executed automatically.
6. Offer the existing save flow. Cancelling the save writes nothing.

While discovery, confirmation or retrieval is pending, the progress notice includes `Cancel: :SybaseCancel`. Typing that command cancels the whole current request; late callbacks cannot publish partial source. Normal cancellation is silent.

The retrieval batch keeps the approved preamble semantics:

```sql
use [database]
go
set nocount on
if db_name() = 'database'
begin
  -- Invocation-specific begin framing is emitted here.
  exec sp_helptext 'object', null, null, 'showsql,ddlgen'
  -- Invocation-specific end framing includes procedure status and @@error.
end
else
begin
  -- Emit an invocation-specific scope failure.
end
go
```

Only text inside a complete invocation-specific frame is presented. Fixed marker-like lines and diagnostic-looking text inside SQL comments or multiline literals remain source data. Missing/duplicate framing, a failed procedure return status or `@@error`, out-of-body server diagnostics, client errors, timeout and empty source produce one structured failure, never truncated success. Streams are decoded separately; stderr cannot complete a source frame. Actual Windows/ASE framing and return-status behavior still require the manual acceptance check. The older legacy browsing mode `showsql,noparams` remains available through `source_mode = 'showsql'`; the wizard always uses `showsql,ddlgen`.

## Public Lua API

Only `require('sybase')` is public. Helpers and underscore-prefixed functions are internal.

```lua
local sybase = require 'sybase'

sybase.setup(opts)                  -- true | nil, error
sybase.open_objects(name)           -- true | nil, error
sybase.source()                     -- true | nil, error
sybase.show_result()                -- window id | nil, error
sybase.completion_toggle()          -- true | nil, error
sybase.completion_refresh()         -- true | nil, error
sybase.completion_enabled()         -- boolean, pure and nonblocking
sybase.context_label(bufnr)         -- string, pure
sybase.context_conflict(bufnr)      -- boolean, pure
sybase.reopen_query(bufnr)          -- true | nil, error
```

Errors are tables with `code`, `step`, `message`, `remedy` and optional `request_id`; raw client output, argv and connection URLs are never included. Optional buffer arguments default to the current buffer. Invalid buffer input to the two readers returns `''`/`false` without a notice.

### Configuration precedence

For every option: explicit `setup` value > legacy global > default.

| Option | Legacy global | Default |
|---|---|---|
| `client` | `g:db_sybase_client` | `'isql'` |
| `width` | `g:db_sybase_width` | `'32000'` |
| `source_mode` | `g:db_sybase_source_mode` | `'catalog'` |
| `timeout_ms` | none | `30000` |

The first successful setup snapshots these values, loads the registry and registers hooks once. Repeating setup with no options or equivalent options is a no-op; different options return `E_ALREADY_SETUP` with guidance to configure before first use or restart. Later changes to legacy globals cannot retarget an initialized plugin.

`integrations.register_reopen_handler` is the optional hook used by an editor visibility guard. It is called once, only when supplied.

## Verification and known limitations

Run the local checks described in [docs/testing.md](docs/testing.md). Tests use a pinned Dadbod checkout and scripted clients; they do not require a live ASE server, network access or credentials.

Known limitations and scope boundaries:

- Windows/ASE author acceptance with the real `isql` client and server is still pending.
- Database names containing `#` may not round-trip through the legacy connection URL after the source buffer is opened. The initial confirmation and retrieval guard still protect the read.
- GitHub Actions checks push and pull requests with Neovim 0.10.0/0.12.1, StyLua and help-tag generation. See [CI runs](https://github.com/aogallo/nvim-sybase/actions/workflows/ci.yml) for the result of each commit. Green CI does not certify a live ASE environment or authorize a merge/release.
- The first release does not claim supported `sqsh` behaviour or any completion/picker provider as mandatory.

## License

MIT. See [LICENSE](LICENSE). The adapter is derived from the author's personal dotfiles configuration; no third-party dependency source is vendored.
