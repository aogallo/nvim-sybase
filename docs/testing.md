# Testing and verification

Commands below run from the plugin checkout. Use Neovim 0.10.0 (minimum) and 0.12.1.
The runner launches every suite in an isolated headless editor with personal packages
disabled, an empty registry, project-local scratch, and pinned Dadbod under `.deps/vim-dadbod`.

The pin is `6d1d41da4873a445c5605f2005ad2c68c99d8770` from `tests/dependencies.json`. The tests do not bootstrap or mutate that checkout. No live ASE server, network access or credentials are needed.

## One-time dependency bootstrap

After cloning https://github.com/aogallo/nvim-sybase, bootstrap the test-only
dependency while network access is available:

```sh
git clone https://github.com/tpope/vim-dadbod.git .deps/vim-dadbod
git -C .deps/vim-dadbod checkout 6d1d41da4873a445c5605f2005ad2c68c99d8770
```

Do not overwrite an existing dependency checkout; verify its revision first.
`.deps/` is ignored, not vendored. Install neither isql nor a live connection
registry for automated tests. Select an already installed Neovim binary for
each runtime check; tests never install an editor.

## Exact commands

Full plugin suite on the default Neovim:

```sh
nvim --headless -u NONE -l ./tests/run.lua --all
```

Run the same command with your Neovim 0.10.0 binary. The author's isolated
minimum-runtime check, from the dotfiles root, uses:

```sh
/Users/allan/dev/projects/nvim-sybase/.deps/tools/nvim-macos-arm64/bin/nvim --headless -u NONE -l /Users/allan/dev/projects/nvim-sybase/tests/run.lua --all
```

Single component, for example setup:

```sh
nvim --headless -u NONE -l ./tests/run.lua --suite setup
```

Valid component names: `adapter`, `connections`, `context`, `query_buffer`, `objects`, `results`, `completion`, `wizard`, `setup`.

Other selections:

```sh
nvim --headless -u NONE -l ./tests/run.lua --self-test
nvim --headless -u NONE -l ./tests/run.lua --dotfiles-consumers /Users/allan/dotfiles/nvim
```

`--dotfiles-consumers` is author-specific: it checks the retained visibility/navigation
suites and facade consumers in a separate dotfiles checkout. It is not required for
standalone plugin verification. `--baseline <original-nvim-path>` is a pre-migration
selection only: it requires the ten original database suites plus two editor
suites. After removal it correctly fails for missing files; use `--all` for the
migrated database regressions instead.

Unknown suites, missing dependencies/fixtures and zero-case selections fail.
The nine component suites contain 65 grouped cases (54 original plus correctness
regressions); process, wizard and public boundary suites add 47 checks, alongside
483 assertions in ten migrated legacy suites. The Lua/autoload adapter boundary
adds 11 grouped cases. Current total: 23 suites and 608
passing assertions/cases on both 0.10.0 and 0.12.1. These mixed counts are not
line coverage or a claim that every legacy assertion is a separate scenario.

## Formatting and help tags

```sh
stylua --check lua plugin tests examples

nvim --headless -u NONE -c 'helptags doc' -c 'qa!'
```

`.github/workflows/ci.yml` runs the standalone harness and full suite on Neovim
0.10.0 and 0.12.1, checks formatting with StyLua 2.4.1, and generates help tags.
It runs on push and pull request with read-only repository permissions and
SHA-pinned actions. Dadbod is provisioned at the revision recorded in
`tests/dependencies.json`; no real ASE service or credentials are used.
The personal dotfiles consumer selection remains a separate local check.

Help tags alone do not validate the public API: `public_api_integration.lua`
also checks documentation against the implemented facade and commands.

## Suite map

- Component suites: `tests/<component>_spec.lua`, six or more cases each.
- Adapter boundary: `tests/process_integration.lua`, `tests/adapter_spec.lua`,
  `tests/adapter_lua_spec.lua` and the two migrated adapter smoke suites.
- Wizard races: `tests/wizard_integration.lua` with the scripted `tests/fixtures/wizard_client.lua`.
- Public surface: `tests/public_api_integration.lua` with real Dadbod autoload discovery and no private or optional providers.
- Migrated legacy regressions: `tests/legacy/*.lua`.
- Fakes never evaluate returned SQL. They emit protocol-safe text or scripted failures.

### Lua/autoload compatibility boundary

Dadbod still discovers `autoload/db/adapter/sybase.vim`; retain this required
forwarding shim even though adapter implementation is owned by internal
`lua/sybase/dadbod.lua`. The wizard calls Lua preparation/decoding directly,
while legacy queries keep the synchronous `db#systemlist` boundary. No public
Lua API was added.

`--suite adapter` includes all five adapter/process/legacy suites (106 grouped
cases/assertions). The new Lua suite checks every forwarding hook, real Dadbod
discovery without setup, direct Lua parity for string/parsed URLs, zero-argument
extensions, Vim boolean/list/dictionary and unknown-existence types, binary
input copying, 255-byte catalog continuation, SQL quoting, editor-independent
case matching and adversarial complete/incomplete DDL transport. Existing legacy
fixtures and assertions remain intact; tests intercept Dadbod's normal boundary,
not a new process or alternate SQL implementation.

Correctness regressions cover credential-safe empty/unsupported browsing and
diagnostic notices; complete marker/error-looking SQL bodies and rejected
missing/duplicate frames; database correction/cancellation after rejection,
timeout or missing client; and setup snapshots that survive legacy-global
mutation in actual wizard and legacy client operations.

## Manual Windows/isql/ASE acceptance (not automated)

Use your own trusted credentials outside tracked files. Record Windows, Neovim,
ASE server and client executable versions, date and the outcome of every step.

1. In the author's personal configuration, confirm clean startup and existing
   object browsing, save cancellation/overwrite, result recall, completion
   toggling and query-draft reopening before accepting the migration.
2. With the real configured client (for example `c:\sql65\BINN\ISQL.EXE`), run
   the reference batch against a non-default database:

   ```sql
   use [chosen_database]
   go
   exec sp_helptext 'owner.chosen_object', null, null, 'showsql,ddlgen'
   go
   ```

3. Run `:SybaseSource` with the same connection, database and object. Compare
   the complete buffer to the reference output, including returned `use`/`drop`
   preamble, long lines and owner-qualified identity. Do not execute the DDL.
4. Check a missing object and a known hidden/no-text object. Expect one safe,
   step-specific failure, no successful partial buffer and no owner fallback.
   Do not claim hidden/absent/forbidden distinctions without server evidence.
5. Check a rejected database, missing executable, nonzero client exit, timeout
   and `:SybaseCancel` during discovery/confirmation/retrieval. The editor must
    remain usable and late results must not open a buffer.
    After a confirmation failure, check that the attempted name remains in a
    correction field; retry explicitly with a valid name or cancel that field.
6. Cancel the save after success: the source buffer remains open, with no file
   written. Verify no source text ran automatically and no shared session
    changed database. Keep sanitized results only; never attach credentials.
7. Compare marker-like lines (`DSOURCE_BEGIN~`, `DSOURCE_END~`,
   `DSCOPE_ERROR~`) and diagnostic-looking lines inside comments/multiline
   literals with the complete manual output. Verify the invocation-specific
   trailer carries successful procedure status and `@@error`, and missing or
   hidden objects yield failure rather than a partial definition. Stub results
   do not prove the real client's framing, flag, encoding or return semantics.

Database names containing `#` retain the accepted later buffer-binding risk;
do not certify lossless execution round trips for them.

## Out of scope

- Real Windows `isql` and ASE server acceptance: requires author validation.
- Real-client/platform acceptance is separate from the hosted editor checks.
  Inspect [CI runs](https://github.com/aogallo/nvim-sybase/actions/workflows/ci.yml)
  for each commit's actual hosted result; CI never queries a real ASE server.
- Live credential validation: the suite uses placeholders and scripted clients only.
