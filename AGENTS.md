# AGENTS.md — slopcode

Neovim plugin: streaming AI chat with tool-use via openai-compatible `/chat/completions` and `/responses` endpoints.

## Commands

```sh
make lint          # check formatting with stylua (--check mode)
make test          # run full test suite (custom mini.test runner, headless Neovim)
make format        # format all Lua files with stylua
```

## Testing

Tests use [mini.test](https://github.com/nvim-mini/mini.test) with busted-style `describe`/`it`/`before_each`. mini.test auto-clones into `.deps/` on first run. Discovery is recursive: core tests live in `tests/`, each extension's in `tests/ext/<name>/`.

- **All tests use child Neovim**: `local child = MiniTest.new_child_neovim()` then `child.restart({ "-u", "scripts/init.lua" })` in `before_each`. The `-u` flag is required — it sets up runtimepath + deps.
- Assertions: `MiniTest.expect.equality(a, b)` / `MiniTest.expect.no_equality(a, b)`
- **Turn tests stub the network**: set `package.loaded['slopcode.api']` and `['slopcode.catalog']` in the child *before* the first `require('slopcode.agent')` (both are taken by top-level requires). See `tests/test_agent.lua`.
- **Turn tests isolate state**: `sessions.save` writes under `stdpath('state')`. Set `vim.env.XDG_STATE_HOME` to a temp dir in the parent before `child.restart` and delete it in `after_each`.
- Tests use temp dirs and a fake litellm (`tests/fixtures/litellm`, `fake_litellm` helper in `tests/helpers.lua`) and fake `lynx`, never the network or the developer's real `~/.agents`.

## Critical Architecture Rules

**Only `renderer.lua` touches the buffer.** All buffer writes flow through the event bus: `events.enqueue(type, data)` → `events.drain()` (16ms batch timer) notifies subscribers, and the default `renderer.lua` subscriber writes to the buffer. Never call `nvim_buf_set_lines`, `append`, or any buffer API from agent, tools, callbacks, or streaming handlers.

**All I/O is async** via Neovim core [`vim.async`](https://neovim.io/doc/user/lua.html#lua-async) coroutines. If you're in a fast event (check `vim.in_fast_event()`), call `sync()` (from `utils.vim`) to yield before any vim.fn/vim.api calls. Blocking APIs will freeze Neovim. `utils/fs.lua` and the sidecar transport (`api.lua`) resume on the main loop, so no `sync()` is needed after their awaits; never resume them in a bare `coroutine.create`.

**Singleton modules, not instances.** `agent.lua`, `events.lua`, `renderer.lua`, `status.lua` store state in module-level locals (prefixed `_`). No `M.new()` pattern. Lifecycle is `attach`/`detach`.

**Notifications go through `status.notify()`**, `status.notify` renders in the winbar AND calls `vim.notify`

## Event bus

`events.lua` is one registry, two dispatch timings. It has no buffer knowledge; `renderer.lua` is the default subscriber and can be swapped out.

- `events.on(type, fn)` registers a handler; the same function is ignored on repeat.
- `events.enqueue(type, data)` queues an outbound event for the next drain. It sets `data.type`, so subscribers receive flat `e.type` / `e.content` batches.
- `events.emit(type, payload)` runs handlers now, in order, inside a `vim.async` task. Handlers mutate `payload` in place and later handlers see the change. A throwing handler enqueues a `status` event and the rest still run. The caller waits on the result, which suspends (not blocks) when the caller is itself a task. Calling it from a fast event raises — schedule with `vim.schedule` first.

`agent.lua` only talks to `events.lua`: it calls `events.emit('before_turn', ctx)` at the top of every loop iteration, before queued messages are injected, and `events.enqueue` for everything it reports.

## Core and extensions

The core is the loop, the `bash` tool, sessions and the bus: `agent`, `api`, `prompt`, `events`, `config`, `sessions`, `tools/bash.lua`. Nothing in the core requires `slopcode.ext` or a tool other than bash. A check: `grep -rn "slopcode\.ext" lua/slopcode/{agent,api,prompt,events,config}.lua` is empty.

Everything else is an extension: `lua/slopcode/ext/<name>/init.lua`, returning only `setup(opts)`. Each directory carries its own modules and tools (`ext/fs/tools/`, `ext/fs/anchors.lua`). Extensions register on `config.tools` and `events.on`, and never require each other.

- `plugin/slopcode.lua` registers the built-ins at startup with default opts. An extension's `setup(opts)` may be called at any time and applies its options on every call (handlers are named module-level functions, so repeat registration is deduped by `events.on`).
- Extension options are one table of defaults merged with the user's: `local opts = { ... }` at the top, `opts = vim.tbl_extend('force', opts, user_opts or {})` in `setup`, read as `opts.x` elsewhere.
- Handlers passed to `events.on` are named module-level functions, so repeat `setup` calls dedupe. An inline closure registers twice.

## File layout

Imports, then constants, then module state, then local helper functions, then exported functions, then `return`. Core modules export `function M.x` and end with `return M`; extensions end with `return { setup = ... }`.
