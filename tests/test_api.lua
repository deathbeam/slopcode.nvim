-- SPDX-License-Identifier: MIT

--- Tests for slopcode.api against python/slopcode_litellm.py with a fake
--- litellm on PYTHONPATH (tests/fixtures/litellm), in a child Neovim.

local child = MiniTest.new_child_neovim()
local fake = require('tests.helpers').fake_litellm(child)

local MODEL = [[
    _G.__model = {
        id = 'm',
        litellm_model = 'openai/m',
        api_base = 'http://x/v1',
        body = function(messages) return { trace = messages[1].content } end,
        headers = { Authorization = 'Bearer secret123', ['X-Test'] = '1' },
        maxTokens = 100,
    }
]]

local function run_stream()
    child.lua([[
        _G.__seen = {}
        _G.__result = nil
        local api = require('slopcode.api')
        local task = vim.async.run(function()
            _G.__result = api.stream({ { role = 'user', content = 'hi' } }, {
                { type = 'function', ['function'] = { name = 'read', description = 'Read a file', parameters = { type = 'object' } } },
            }, {
                model = _G.__model,
                temperature = 0.2,
                max_tokens = 50,
                reasoning_effort = 'low',
                on_start = function(cancel)
                    _G.__cancel = cancel
                end,
                on_reasoning = function(text)
                    _G.__seen[#_G.__seen + 1] = 'reasoning:' .. text
                end,
                on_content = function(text)
                    _G.__seen[#_G.__seen + 1] = 'content:' .. text
                end,
            })
        end)
        task:wait(10000)
    ]])
end

before_each(function()
    child.restart({ '-u', 'scripts/init.lua' })
    fake.install()
    child.lua(MODEL)
end)

after_each(function()
    child.stop()
end)

describe('api.stream via litellm sidecar', function()
    it('streams reasoning/content in order and returns tool calls, usage, finish reason', function()
        run_stream()
        MiniTest.expect.equality(child.lua_get('_G.__seen'), {
            'reasoning:thinking ',
            'content:Hello ',
            'content:world',
        })
        local r = child.lua_get('_G.__result')
        MiniTest.expect.equality(r.content, 'Hello world')
        MiniTest.expect.equality(r.reasoning, 'thinking ')
        MiniTest.expect.equality(r.finish_reason, 'tool_calls')
        MiniTest.expect.equality(#r.thinking_blocks, 1)
        MiniTest.expect.equality(r.thinking_blocks[1].type, 'thinking')
        MiniTest.expect.equality(r.thinking_blocks[1].thinking, 'thinking ')
        MiniTest.expect.equality(r.thinking_blocks[1].signature, 'sig-fake')
        MiniTest.expect.equality(r.usage.prompt_tokens, 11)
        MiniTest.expect.equality(r.usage.completion_tokens, 7)
        MiniTest.expect.equality(r.usage.prompt_tokens_details.cached_tokens, 3)
        MiniTest.expect.equality(r.usage.prompt_tokens_details.cache_write_tokens, 2)
        -- contiguous, OpenAI shape, arguments accumulated across deltas
        MiniTest.expect.equality(#r.tool_calls, 2)
        MiniTest.expect.equality(r.tool_calls[1].id, 'call_1')
        MiniTest.expect.equality(r.tool_calls[1].type, 'function')
        MiniTest.expect.equality(r.tool_calls[1]['function'].name, 'read')
        MiniTest.expect.equality(r.tool_calls[1]['function'].arguments, '{"path":"a.txt"}')
        MiniTest.expect.equality(r.tool_calls[2].id, 'call_2')
        MiniTest.expect.equality(r.tool_calls[2]['function'].name, 'bash')
        MiniTest.expect.equality(r.tool_calls[2]['function'].arguments, '{"command":"ls"}')
    end)

    it('derives model/api_base, moves Bearer auth, forwards params unconditionally', function()
        run_stream()
        local records = fake.records()
        MiniTest.expect.equality(#records, 1)
        local rec = records[1]
        MiniTest.expect.equality(rec.api_key, 'secret123')
        MiniTest.expect.equality((rec.extra_headers or {}).Authorization, nil)
        MiniTest.expect.equality(rec.extra_headers['X-Test'], '1')
        MiniTest.expect.equality(rec.model, 'openai/m')
        MiniTest.expect.equality(rec.api_base, 'http://x/v1')
        MiniTest.expect.equality(rec.extra_body.trace, 'hi')
        MiniTest.expect.equality(rec.temperature, 0.2)
        MiniTest.expect.equality(rec.max_tokens, 50)
        MiniTest.expect.equality(rec.reasoning_effort, 'low')
        MiniTest.expect.equality(rec.stream, true)
        MiniTest.expect.equality(rec.drop_params, true)
        MiniTest.expect.equality(rec.stream_options.include_usage, true)
        MiniTest.expect.equality(#rec.tools, 1)
        MiniTest.expect.equality(rec.tools[1].type, 'function')
        MiniTest.expect.equality(rec.tools[1]['function'].name, 'read')
        MiniTest.expect.equality(rec.tools[1]['function'].parameters.type, 'object')
    end)

    it('cancel returns { aborted = true }', function()
        fake.set_delay(0.3)
        child.lua([[
            _G.__seen = {}
            local api = require('slopcode.api')
            local task = vim.async.run(function()
                _G.__result = api.stream({ { role = 'user', content = 'hi' } }, {}, {
                    model = _G.__model,
                    on_start = function(cancel)
                        vim.defer_fn(cancel, 150)
                    end,
                    on_content = function(text)
                        _G.__seen[#_G.__seen + 1] = text
                    end,
                })
            end)
            task:wait(10000)
        ]])
        local r = child.lua_get('_G.__result')
        MiniTest.expect.equality(r.aborted, true)
        MiniTest.expect.equality(r.error, nil)
    end)

    it('a bad config.python returns an error naming config.python', function()
        child.lua([[
            require('slopcode.config').python = 'definitely-missing-python-xyz'
            local api = require('slopcode.api')
            local task = vim.async.run(function()
                _G.__result = api.stream({ { role = 'user', content = 'hi' } }, {}, { model = _G.__model })
            end)
            task:wait(10000)
        ]])
        local r = child.lua_get('_G.__result')
        MiniTest.expect.no_equality(r.error, nil)
        MiniTest.expect.no_equality(r.error:find('config.python', 1, true), nil)
        MiniTest.expect.no_equality(r.error:find('definitely-missing-python-xyz', 1, true), nil)
    end)

    it('api.complete returns the stream result directly', function()
        child.lua([[
            local api = require('slopcode.api')
            local task = vim.async.run(function()
                _G.__result = api.complete({ { role = 'user', content = 'hi' } }, { model = _G.__model })
            end)
            task:wait(10000)
        ]])
        local r = child.lua_get('_G.__result')
        MiniTest.expect.equality(r.content, 'Hello world')
        MiniTest.expect.equality(r.usage.prompt_tokens, 11)
    end)

    it('empty stream returns an error', function()
        child.fn.setenv('SLOPECODE_FAKE_LITELLM_EMPTY', '1')
        child.lua([[
            local api = require('slopcode.api')
            local task = vim.async.run(function()
                _G.__result = api.stream({ { role = 'user', content = 'hi' } }, {}, { model = _G.__model })
            end)
            task:wait(10000)
        ]])
        local r = child.lua_get('_G.__result')
        MiniTest.expect.equality(r.content, nil)
        MiniTest.expect.no_equality(r.error, nil)
        MiniTest.expect.no_equality(r.error:find('response ended without content or tool calls', 1, true), nil)
    end)

    it('replays thinking_blocks on the request after a tool call', function()
        run_stream()
        child.lua([[
            local api = require('slopcode.api')
            local r = _G.__result
            local task = vim.async.run(function()
                _G.__result2 = api.stream({
                    { role = 'user', content = 'hi' },
                    { role = 'assistant', content = r.content, reasoning_content = r.reasoning, thinking_blocks = r.thinking_blocks, tool_calls = r.tool_calls },
                    { role = 'tool', content = 'tool output', tool_call_id = r.tool_calls[1].id },
                }, {}, { model = _G.__model })
            end)
            task:wait(10000)
        ]])
        local records = fake.records()
        MiniTest.expect.equality(#records, 2)
        local assistant = records[2].messages[2]
        MiniTest.expect.equality(assistant.role, 'assistant')
        MiniTest.expect.equality(#assistant.thinking_blocks, 1)
        MiniTest.expect.equality(assistant.thinking_blocks[1].type, 'thinking')
        MiniTest.expect.equality(assistant.thinking_blocks[1].thinking, 'thinking ')
        MiniTest.expect.equality(assistant.thinking_blocks[1].signature, 'sig-fake')
        MiniTest.expect.equality(child.lua_get('_G.__result2.content'), 'Hello world')
    end)

    it('cancel resolves promptly when the provider iterator never yields', function()
        child.fn.setenv('SLOPECODE_FAKE_LITELLM_STALL', '1')
        child.lua([[
            local api = require('slopcode.api')
            local task = vim.async.run(function()
                _G.__result = api.stream({ { role = 'user', content = 'hi' } }, {}, {
                    model = _G.__model,
                    on_start = function(cancel) vim.defer_fn(cancel, 150) end,
                })
            end)
            task:wait(5000)
            -- task:wait returns nil on this Neovim; completion = result set.
            _G.__waited = (_G.__result ~= nil)
        ]])
        MiniTest.expect.equality(child.lua_get('_G.__waited'), true)
        local r = child.lua_get('_G.__result')
        MiniTest.expect.equality(r.aborted, true)
        MiniTest.expect.equality(r.error, nil)
    end)

    it('closing the sidecar stdin ends the process even with a stalled stream', function()
        child.fn.setenv('SLOPECODE_FAKE_LITELLM_STALL', '1')
        local info = child.lua([[
            local script = vim.api.nvim_get_runtime_file('python/slopcode_litellm.py', false)[1]
            local exited = nil
            local proc = vim.system({ vim.fn.exepath('python3'), script }, {
                text = true,
                stdin = true,
                env = vim.fn.environ(),
                stdout = function() end,
                stderr = function() end,
            }, function(res) exited = res end)
            proc:write(vim.json.encode({ id = 1, op = 'stream', request = { model = 'openai/m', messages = { { role = 'user', content = 'hi' } } } }) .. '\n')
            -- Give the worker time to block in the fake iterator.
            vim.wait(500, function() return false end, 50)
            proc:write(nil) -- close stdin
            local ok = vim.wait(5000, function() return exited ~= nil end, 50)
            return { ok = ok, code = exited and exited.code }
        ]])
        MiniTest.expect.equality(info.ok, true)
        MiniTest.expect.equality(info.code, 0)
    end)

    it('changing config.python fails pending requests on the old sidecar', function()
        fake.set_delay(1)
        child.lua([[
            _G.__r1 = nil
            _G.__r2 = nil
            _G.__started = false
            local api = require('slopcode.api')
            local config = require('slopcode.config')
            local t1 = vim.async.run(function()
                _G.__r1 = api.stream({ { role = 'user', content = 'hi' } }, {}, {
                    model = _G.__model,
                    on_start = function() _G.__started = true end,
                })
            end)
            vim.wait(5000, function() return _G.__started end, 20)
            config.python = vim.fn.exepath('python3')
            vim.fn.setenv('SLOPECODE_FAKE_LITELLM_DELAY', '0')
            local t2 = vim.async.run(function()
                _G.__r2 = api.stream({ { role = 'user', content = 'hi' } }, {}, { model = _G.__model })
            end)
            t1:wait(10000)
            t2:wait(10000)
            _G.__w1 = (_G.__r1 ~= nil)
            _G.__w2 = (_G.__r2 ~= nil)
        ]])
        MiniTest.expect.equality(child.lua_get('_G.__w1'), true)
        MiniTest.expect.equality(child.lua_get('_G.__w2'), true)
        local r1 = child.lua_get('_G.__r1')
        MiniTest.expect.no_equality(r1.error, nil)
        MiniTest.expect.no_equality(r1.error:find('replaced', 1, true), nil)
        MiniTest.expect.equality(child.lua_get('_G.__r2.content'), 'Hello world')
    end)

    it('resumes on the main loop after stream and models awaits', function()
        child.lua([[
            _G.__flags = {}
            local api = require('slopcode.api')
            local events = require('slopcode.events')
            local task = vim.async.run(function()
                _G.__result = api.stream({ { role = 'user', content = 'hi' } }, {}, {
                    model = _G.__model,
                    on_content = function()
                        _G.__flags.content_fast = vim.in_fast_event()
                    end,
                })
                _G.__flags.after_stream_fast = vim.in_fast_event()
                _G.__flags.emit_after_stream = pcall(events.emit, 'before_turn', {})
                _G.__models = api.models({ provider = 'anthropic', api_base = 'http://x/v1' })
                _G.__flags.after_models_fast = vim.in_fast_event()
                _G.__flags.emit_after_models = pcall(events.emit, 'before_turn', {})
            end)
            -- Bounded so a dispatch regression fails instead of hanging the suite.
            task:wait(10000)
        ]])
        local flags = child.lua_get('_G.__flags')
        MiniTest.expect.equality(flags.content_fast, false)
        MiniTest.expect.equality(flags.after_stream_fast, false)
        MiniTest.expect.equality(flags.emit_after_stream, true)
        MiniTest.expect.equality(flags.after_models_fast, false)
        MiniTest.expect.equality(flags.emit_after_models, true)
        MiniTest.expect.equality(child.lua_get('_G.__result.content'), 'Hello world')
        local m = child.lua_get('_G.__models')
        MiniTest.expect.equality(m.error, nil)
        MiniTest.expect.no_equality(#m.models, 0)
    end)
end)
