-- SPDX-License-Identifier: MIT

local config = {
    --- @type string '<endpoint>/<upstream model id>', split on the FIRST '/'
    model = 'ollama/llama3',

    --- @type string Python interpreter for the litellm sidecar (needs `litellm` installed)
    python = 'python3',

    --- @type decimal?
    temperature = nil,

    --- @type 'none' | 'low' | 'medium' | 'high'
    reasoning_effort = 'medium',

    --- @type boolean whether to hide reasoning tokens in the UI
    hide_reasoning = false,

    --- @type integer clamp for maximum tokens in model output
    clamp_output_tokens = 32000,

    --- @type table window options for the chat panel
    window = {
        --- @type 'vertical' | 'horizontal' | 'float' | 'replace'
        layout = 'vertical',
        --- @type number fractional (0-1) or absolute (>1) width
        width = 0.5,
        --- @type number fractional (0-1) or absolute (>1) height
        height = 0.5,
        --- @type 'editor' | 'win' | 'cursor' | 'mouse' only for 'float' layout
        relative = 'editor',
        --- @type 'none' | 'single' | 'double' | 'rounded' | 'solid' | 'shadow'
        border = 'single',
        --- @type integer? row position (centered if nil)
        row = nil,
        --- @type integer? column position (centered if nil)
        col = nil,
        --- @type string title shown in the floating window border
        title = 'slopcode',
        --- @type string? footer shown in the floating window border
        footer = nil,
        --- @type integer z-index for float stacking
        zindex = 1,
        --- @type integer window transparency 0-100 (0 = opaque)
        blend = 0,
    },

    --- @type string system prompt
    system_prompt = [=[You are an expert coding assistant operating inside Neovim. You help users by reading files, executing commands, editing code, and writing new files.

Available tools:
${PROMPT_SNIPPETS}

Guidelines:
- Be concise in your responses
- Show file paths clearly when working with files
- Always use tools to create, modify, or inspect files and the editor
${PROMPT_GUIDELINES}

Neovim documentation (read only when the user asks about Neovim/Vim itself, its API, options, keymaps, or built-in features):
- ${VIMRUNTIME}/doc
- help.txt is the main index (start here for any topic)
- Each .txt file is a help document, e.g. options.txt, fold.txt, map.txt
- Files contain cross-references like |topic| — follow them by reading the referenced section
- When exploring a topic, read the file completely and follow cross-references to related docs
- Use ls when available, otherwise bash, to list files in a doc/ directory and read when available, otherwise bash, to open a .txt file
- Use grep when available, otherwise bash, inside doc/ directory to find specific topics across files

Previous conversations with you are saved as XML files in this directory (per-project):
- ${SESSIONS_DIR}
- Use grep when available, otherwise bash, to search across them or read a specific file
- Check this when the user asks about something you discussed before, or when
  the user's question references topics/decisions from earlier sessions

Current date: ${DATE}
Current working directory: ${CWD}]=],

    --- @type table<string, table> endpoints by name (no '/'): { url, provider?, headers?, body?, models?, api_key? }
    -- url: base URL (sent to litellm as api_base), trailing `/` stripped.
    -- provider: litellm provider prefix (`provider .. '/' .. model id`), default `openai`;
    -- a model row may override it (and `url`/`api_base`) per model.
    -- headers: table or `function(messages?) -> table`, optional.
    -- body: table or `function(messages?) -> table`, optional, sent as `extra_body`.
    -- models: `function(endpoint) -> model[]`, async, default `require('slopcode.models').list`.
    endpoints = {
        ollama = { url = 'http://localhost:11434/v1' },
        litellm = { url = 'http://localhost:4000/v1' },
        -- opencode = { url = 'https://opencode.ai/zen/v1',
        --     headers = require('slopcode.headers').bearer('OPENCODE_API_KEY') }
        -- opencode_go = { url = 'https://opencode.ai/inference/go/v1',
        --     headers = require('slopcode.headers').bearer('OPENCODE_API_KEY') }
        -- mistral = { url = 'https://api.mistral.ai/v1', provider = 'mistral',
        --     headers = require('slopcode.headers').bearer('MISTRAL_API_KEY') }
        -- openrouter = { url = 'https://openrouter.ai/api/v1',
        --     headers = require('slopcode.headers').bearer('OPENROUTER_API_KEY') }
        -- anthropic = { url = 'https://api.anthropic.com', provider = 'anthropic',
        --     headers = require('slopcode.headers').bearer('ANTHROPIC_API_KEY') }
        -- inferhub = { url = 'https://api.inferhub.dev/v1',
        --     headers = require('slopcode.headers').bearer('INFERHUB_API_KEY'),
        --     models = require('slopcode.models').map(require('slopcode.models').list, function(m)
        --         if m.id:find('claude', 1, true) then
        --             m.provider = 'anthropic'
        --             m.url = 'https://api.inferhub.dev'
        --         end
        --         return m
        --     end) }
    },

    --- @type table<string, table> tool implementations that can be called by the model
    tools = {
        bash = require('slopcode.tools.bash'),
    },
}

return config
