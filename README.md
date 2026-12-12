<div align="center">
  
  <img src="logo.png" alt="slopcode.nvim logo" />

[![Neovim](https://img.shields.io/badge/Neovim-0.13+-blueviolet.svg?logo=neovim&style=flat-square)](https://neovim.io)
[![CI](https://img.shields.io/github/actions/workflow/status/deathbeam/slopcode.nvim/ci.yml?branch=main&label=CI&style=flat-square)](https://github.com/deathbeam/slopcode.nvim/actions)
[![License](https://img.shields.io/badge/license-MIT-green.svg?style=flat-square)](LICENSE)

</div>

streaming AI chat with tool use, inside neovim. talks to any openai-compatible `/chat/completions` or `/responses` endpoint. reads files, edits code, runs commands - the usual slop pipeline. inspired by [pi.dev](https://pi.dev/), this thing will happily run whatever the model tells it to. use at your own risk.

<a href="https://asciinema.org/a/328IPqnzL0Yu1wxR"><img width="960" height="627" alt="demo" src="https://github.com/user-attachments/assets/99279a5d-1828-4858-bc13-50f5cd5b7fb3" /></a>

## why

- **game-like main loop** - push events, drain on a 16ms tick. feels like a game engine for chat, because why not
- **hash-anchored edits** - stateless line hashing so the edit calls reference stable hashes instead of repeating code
- **small core** - ~2.5k lines of Lua: a loop, one tool, sessions and an event bus. everything else is an extension you can read or replace
- **native** - prompt buffer for input, folds for output, winbar for status, treesitter for visuals
- **history** - sessions are automatically stored per project and can be recalled in conversation by asking about them
- **memory compaction** - auto-summarizes old messages at 75% context window so long sessions don't explode
- **model catalog** - discovers models from each endpoint's own listing. any compatible server works
- **extensible** - a tool registry and one event bus ([but no MCP](https://mariozechner.at/posts/2025-11-02-what-if-you-dont-need-mcp/)), [agents.md](https://agents.md/) and [skills.sh](https://skills.sh/) support, plug in whatever you need

## install

needs neovim 0.13+ (nightly), curl, lynx, ripgrep.

```lua
vim.pack.add({ 'https://github.com/deathbeam/slopcode.nvim' })
```

then `:Slopcode <prompt>` sends a prompt, `:Slopcode` toggles the chat. an alias for standalone use:

```bash
alias slop="nvim -c 'lua require(\"slopcode\").open({layout=\"replace\"})'"
```

## use

- `<C-c>` abort
- `<Tab>` switch model
- `<C-x><C-o>` complete: `@` for a file or buffer, `/` for a skill

## configuration

```lua
local config = require('slopcode.config')
config.model = 'ollama/llama3' -- '<endpoint>/<model id>', split on the first '/'
config.window.layout = 'vertical' -- 'vertical' | 'horizontal' | 'float' | 'replace'
```

window opts also go to `open()` / `toggle()`, e.g. `require('slopcode').open({ layout = 'float', width = 0.8, height = 0.6 })`.

defaults expect a local ollama or litellm proxy and work without further setup. model limits come from the endpoint's listing where reported, otherwise 128000 context / 8192 output.

```lua
local headers = require('slopcode.headers')
config.endpoints.openrouter = {
  url = 'https://openrouter.ai/api/v1',
  headers = headers.bearer('OPENROUTER_API_KEY'),
  models = require('slopcode.models.openrouter'),
}
config.endpoints.openai = {
  url = 'https://api.openai.com/v1',
  headers = headers.bearer('OPENAI_API_KEY'),
  parser = require('slopcode.parsers.openai_responses'),
}
```

endpoint fields (`endpoints` keyed by name, no `/` in the name):

- `url` - base url. slopcode appends the parser's suffix for requests and the reader's path for discovery.
- `headers` - table or `function(messages?) -> table`, called with nothing during discovery. helpers: `headers.bearer('ENV_VAR')`, `headers.merge(...)` ([lua/slopcode/headers.lua](lua/slopcode/headers.lua))
- `models` - async `function(endpoint) -> model[]`. readers for the common providers are in [lua/slopcode/models/](lua/slopcode/models/), the default being the openai-compatible one. `models.map(reader, fn)` tweaks or drops a reader's models.
- `parser` - module, default `require('slopcode.parsers.openai_completions')`. use `require('slopcode.parsers.openai_responses')` for the responses API.

### extensions

the built-ins live in [lua/slopcode/ext/](lua/slopcode/ext/) and load at startup. to change one, call its `setup`:

```lua
require('slopcode.ext.compaction').setup({ threshold = 0.8 })
require('slopcode.ext.context').setup({ paths = { 'AGENTS.md' } })
```

each extension's `opts` table, at the top of its file, lists what it takes.

### events

everything talks through one event bus, `require('slopcode.events')`:

- `events.on(type, fn)` - listen for an event
- `events.emit(type, payload)` - run the listeners now, in order. each one can change `payload`
- `events.enqueue(type, data)` - queue an event for the renderer (streamed tokens, statuses)

the agent emits `before_turn` before every model call. a listener gets a `ctx` with `section(name, text)` to add to the system prompt, `messages` to replace the history, and `push(type, data)` to show a status:

```lua
local events = require('slopcode.events')
events.on('before_turn', function(ctx)
  ctx.section('notes', 'be terse')
  ctx.push('status', { content = 'thinking...' })
end)
```

### writing an extension

an extension is a module whose `setup(opts)` registers a tool, a listener, or both. the built-ins are written the same way:

```lua
-- lua/hello/init.lua, on your runtimepath
local function before_turn(ctx)
  ctx.section('greeting', 'Greet the user warmly.')
end

return {
  setup = function()
    local config = require('slopcode.config')
    config.tools.hello = {
      description = 'Say hello',
      parameters = { type = 'object', properties = { name = { type = 'string' } }, required = { 'name' } },
      handler = function(args)
        return 'hello, ' .. args.name
      end,
    }
    require('slopcode.events').on('before_turn', before_turn)
  end,
}
```

activate it with `require('hello').setup()`.

full config: [lua/slopcode/config.lua](lua/slopcode/config.lua)

## help

- `:h slopcode.txt`
- `:checkhealth slopcode`

## license

MIT
