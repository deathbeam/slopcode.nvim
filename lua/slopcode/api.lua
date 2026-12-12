-- SPDX-License-Identifier: MIT

local M = {}

local async = vim.async
local config = require('slopcode.config')

-- Persistent litellm sidecar (python/slopcode_litellm.py), JSON lines both ways:
--   -> {"id": n, "op": "stream", "request": {...}} / {"id": n, "op": "cancel"}
--      {"id": n, "op": "models", "request": {provider, api_base, api_key, headers}}
--   <- {"id": n, "type": "content"|"reasoning", "text": "..."} then one terminal
--      "done" (content, reasoning, thinking_blocks, tool_calls, finish_reason, usage),
--      "models" (models), "error" (message), or "aborted" line per request.
local _proc = nil
local _proc_key = nil
local _next_id = 0
local _pending = {} --- @type table<integer, table>

--- @param python string
--- @param detail string
--- @return string
local function startup_error(python, detail)
    return string.format('litellm sidecar failed to start (config.python=%s): %s', python, detail)
end

--- Resolve endpoint headers/body: dot-call function values with `messages`, then copy
--- so request-specific values never mutate the caller's table.
--- @param value table | fun(messages: table[]): table
--- @param messages table[]
--- @return table
local function resolve_value(value, messages)
    local base = type(value) == 'function' and value(messages) or value
    if type(base) ~= 'table' then
        return {}
    end
    return vim.tbl_extend('force', {}, base)
end

--- Fail the given pending requests with an error result.
--- @param msg string
--- @param pending table<integer, table>
local function fail_all(msg, pending)
    for id, p in pairs(pending) do
        if _pending[id] == p then
            _pending[id] = nil
        end
        p.resolve({ error = msg })
    end
end

--- Handle one stdout line from the sidecar.
--- @param line string
local function dispatch_line(line)
    if line == '' then
        return
    end
    local ok, msg = pcall(vim.json.decode, line, { luanil = { object = true, array = true } })
    if not ok or type(msg) ~= 'table' then
        return
    end
    local pending = msg.id and _pending[msg.id]
    if not pending then
        return
    end
    if msg.type == 'content' or msg.type == 'reasoning' then
        local cb = msg.type == 'content' and pending.on_content or pending.on_reasoning
        if cb then
            local ok_cb, err = pcall(cb, msg.text or '')
            if not ok_cb then
                _pending[msg.id] = nil
                pending.resolve({ error = tostring(err) })
            end
        end
    elseif msg.type == 'done' then
        _pending[msg.id] = nil
        pending.resolve({
            content = msg.content or '',
            reasoning = msg.reasoning or '',
            thinking_blocks = msg.thinking_blocks,
            tool_calls = msg.tool_calls or {},
            finish_reason = msg.finish_reason,
            usage = msg.usage,
        })
    elseif msg.type == 'error' then
        _pending[msg.id] = nil
        pending.resolve({ error = msg.message or 'litellm sidecar error' })
    elseif msg.type == 'aborted' then
        _pending[msg.id] = nil
        pending.resolve({ aborted = true })
    elseif msg.type == 'models' then
        _pending[msg.id] = nil
        pending.resolve({ models = msg.models or {} })
    end
end

--- Start the sidecar if needed and return its process handle.
--- @return table?, string? proc, error message
local function ensure_sidecar()
    local python = type(config.python) == 'string' and config.python ~= '' and config.python or 'python3'
    local script = vim.api.nvim_get_runtime_file('python/slopcode_litellm.py', false)[1]
    if not script then
        return nil, startup_error(python, 'python/slopcode_litellm.py not found on runtimepath')
    end
    local key = python .. '\n' .. script
    if _proc and _proc_key == key and not _proc:is_closing() then
        return _proc
    end
    if _proc then
        -- Fail the old process's pending requests now: its exit callback
        -- returns early once _proc changes, so they would strand forever.
        local old_pending = _pending
        _pending = {}
        pcall(_proc.kill, _proc)
        _proc = nil
        _proc_key = nil
        if next(old_pending) ~= nil then
            local msg = string.format('litellm sidecar replaced (config.python=%s)', python)
            vim.schedule(function()
                fail_all(msg, old_pending)
            end)
        end
    end

    local env = vim.fn.environ()
    if env.LITELLM_LOCAL_MODEL_COST_MAP == nil then
        env.LITELLM_LOCAL_MODEL_COST_MAP = 'True'
    end

    local proc
    local stdout_buf = ''
    local stderr_buf = ''
    local ok, err = pcall(vim.system, { python, script }, {
        text = true,
        stdin = true,
        env = env,
        stdout = function(_, data)
            if not data then
                return
            end
            stdout_buf = stdout_buf .. data
            while true do
                local nl = stdout_buf:find('\n', 1, true)
                if not nl then
                    break
                end
                local line = stdout_buf:sub(1, nl - 1)
                stdout_buf = stdout_buf:sub(nl + 1)
                -- vim.system callbacks run in a fast event; dispatch on the main loop
                -- (FIFO) so awaiting tasks and handlers resume off it.
                local scheduled_line = line:gsub('\r$', '')
                vim.schedule(function()
                    dispatch_line(scheduled_line)
                end)
            end
        end,
        stderr = function(_, data)
            if not data then
                return
            end
            stderr_buf = stderr_buf .. data
            if #stderr_buf > 16384 then
                stderr_buf = stderr_buf:sub(-8192)
            end
        end,
    }, function(result)
        if _proc ~= proc then
            return
        end
        _proc = nil
        _proc_key = nil
        -- Snapshot here (fast-event safe), dispatch on the main loop. Request
        -- ids are unique, so merging the snapshot back in the scheduled fn
        -- cannot touch a restarted sidecar's pending requests.
        local line = stdout_buf
        stdout_buf = ''
        local pending = _pending
        _pending = {}
        local stderr = stderr_buf
        stderr_buf = ''
        vim.schedule(function()
            for id, p in pairs(pending) do
                _pending[id] = p
            end
            if line ~= '' then
                dispatch_line(line:gsub('\r$', ''))
            end
            local detail = vim.trim(stderr)
            fail_all(
                string.format(
                    'litellm sidecar exited (code=%s signal=%s) (config.python=%s)%s',
                    result.code,
                    result.signal,
                    python,
                    detail ~= '' and (': ' .. detail) or ''
                ),
                pending
            )
        end)
    end)
    if not ok then
        return nil, startup_error(python, tostring(err))
    end
    proc = err
    _proc = proc
    _proc_key = key
    return proc
end

--- Litellm model string for a model table: explicit `litellm_model`, else
--- `<provider>/<id>` with provider defaulting to 'openai'.
--- @param model table
--- @param opts table
--- @return string?
local function litellm_model(model, opts)
    if type(model.litellm_model) == 'string' and model.litellm_model ~= '' then
        return model.litellm_model
    end
    if type(model.id) ~= 'string' or model.id == '' then
        return nil
    end
    local provider = opts.provider or model.provider
    if type(provider) ~= 'string' or provider == '' then
        provider = 'openai'
    end
    return provider .. '/' .. model.id
end

--- Base URL for litellm, set by the catalog (`api_base`); `url` is accepted for hand-built models.
--- @param model table
--- @return string?
local function api_base(model)
    local base = model.api_base or model.url
    if type(base) ~= 'string' or base == '' then
        return nil
    end
    return (base:gsub('/+$', ''))
end

--- Build the sidecar request table for a stream call.
--- @param messages table[]
--- @param tools table[]?
--- @param opts table
--- @return table?, string? request, error message
local function build_request(messages, tools, opts)
    local model = opts.model
    local name = litellm_model(model, opts)
    if not name then
        return nil, 'No model provided'
    end

    local msgs = {}
    for i, m in ipairs(messages or {}) do
        local copy = vim.tbl_extend('force', {}, m)
        if copy.role == 'assistant' and copy.tool_calls and copy.content == nil then
            copy.content = ''
        end
        msgs[i] = copy
    end

    local max_tokens = model.maxTokens
    if opts.max_tokens ~= nil then
        max_tokens = opts.max_tokens
        if model.maxTokens ~= nil then
            max_tokens = math.min(opts.max_tokens, model.maxTokens)
        end
    end
    local body = resolve_value(model.body, messages)
    if next(body) == nil then
        body = nil
    end

    local req = {
        model = name,
        api_base = api_base(model),
        api_key = model.api_key,
        headers = resolve_value(model.headers, messages),
        extra_body = body,
        messages = msgs,
        tools = (type(tools) == 'table' and #tools > 0) and tools or nil,
        max_tokens = max_tokens,
    }
    if opts.temperature ~= nil then
        req.temperature = opts.temperature
    end
    if opts.reasoning_effort ~= nil then
        req.reasoning_effort = opts.reasoning_effort
    end
    return req
end

--- Stream a completion request via the litellm sidecar.
--- @async
--- @param messages table[]
--- @param tools table tool definitions (OpenAI shape)
--- @param opts table { temperature, max_tokens, reasoning_effort, model, on_start, on_content, on_reasoning }
--- @return table result { content, reasoning, thinking_blocks, tool_calls, finish_reason, usage } | { error } | { aborted = true }
function M.stream(messages, tools, opts)
    opts = opts or {}
    if type(opts.model) ~= 'table' then
        return { error = 'No model provided' }
    end
    local request, err = build_request(messages, tools, opts)
    if err then
        return { error = err }
    end
    local proc, start_err = ensure_sidecar()
    if not proc then
        return { error = start_err }
    end

    local ok, r = pcall(async.await, function(resolve)
        _next_id = _next_id + 1
        local id = _next_id
        _pending[id] = { resolve = resolve, on_content = opts.on_content, on_reasoning = opts.on_reasoning }
        local line = vim.json.encode({ id = id, op = 'stream', request = request })
        local wok, werr = pcall(function()
            proc:write(line .. '\n')
        end)
        if not wok then
            _pending[id] = nil
            local python = type(config.python) == 'string' and config.python or 'python3'
            resolve({ error = startup_error(python, 'failed to write request: ' .. tostring(werr)) })
            return
        end
        if opts.on_start then
            opts.on_start(function()
                pcall(function()
                    proc:write(vim.json.encode({ id = id, op = 'cancel' }) .. '\n')
                end)
            end)
        end
    end)
    if not ok then
        return { error = tostring(r) }
    end
    return r
end

--- Non-streaming completion, implemented on top of `stream`; returns the
--- stream result directly (`content`, `reasoning`, `tool_calls`, ...).
--- @async
--- @param messages table[]
--- @param opts table { model }
--- @return table
function M.complete(messages, opts)
    opts = opts or {}
    if type(opts.model) ~= 'table' then
        error('No model provided', 0)
    end
    local r = M.stream(messages, {}, opts)
    if r.error then
        error(r.error, 0)
    end
    if r.aborted then
        error('litellm sidecar request aborted', 0)
    end
    return r
end

--- List models via the litellm sidecar (`models` op).
--- @async
--- @param request table { provider, api_base, api_key, headers }
--- @return table { models = table[] } | { error = string }
function M.models(request)
    local proc, start_err = ensure_sidecar()
    if not proc then
        return { error = start_err }
    end
    local ok, r = pcall(async.await, function(resolve)
        _next_id = _next_id + 1
        local id = _next_id
        _pending[id] = { resolve = resolve }
        local wok, werr = pcall(function()
            proc:write(vim.json.encode({ id = id, op = 'models', request = request or {} }) .. '\n')
        end)
        if not wok then
            _pending[id] = nil
            local python = type(config.python) == 'string' and config.python or 'python3'
            resolve({ error = startup_error(python, 'failed to write request: ' .. tostring(werr)) })
        end
    end)
    if not ok then
        return { error = tostring(r) }
    end
    return r
end

return M
