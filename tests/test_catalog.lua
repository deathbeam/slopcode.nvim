-- SPDX-License-Identifier: MIT

--- Tests for slopcode.catalog (endpoint resolver); fake curl on PATH for the default reader

local child = MiniTest.new_child_neovim()

local fake = require('tests.helpers').fake_curl(child)

-- Normalize a resolved model in the child (parsers are tables of functions, so
-- report identity/suffix instead of returning the tables themselves).
local NORM = [[
    local function norm(m, p)
        if not m then
            return nil
        end
        local out = {
            id = m.id,
            name = m.name,
            key = m.key,
            url = m.url,
            contextWindow = m.contextWindow,
            maxTokens = m.maxTokens,
            reasoning = m.reasoning,
            temperature = m.temperature,
            headers_type = type(m.headers),
            parser_suffix = p and p.suffix or nil,
            is_completions = p == require('slopcode.parsers.openai_completions'),
            is_responses = p == require('slopcode.parsers.openai_responses'),
        }
        if type(m.headers) == 'table' then
            out.headers = m.headers
        end
        if type(m.input) == 'table' then
            out.input = m.input
        end
        return out
    end
]]

--- Set config.model/endpoints in the child from a Lua chunk, then clear the catalog cache.
local function set_config(code)
    child.lua([[
        local config = require('slopcode.config')
    ]] .. code .. [[
        require('slopcode.catalog').invalidate()
    ]])
end

--- Call catalog.model() in an async task in the child; returns { ok, has_model, has_parser, model }.
local function call_model()
    return child.lua(NORM .. [[
        local catalog = require('slopcode.catalog')
        local task = vim.async.run(function()
            local ok, m, p = pcall(catalog.model)
            return { ok = ok, has_model = m ~= nil, has_parser = p ~= nil, model = norm(m, p) }
        end)
        return task:wait()
    ]])
end

--- Call catalog.build() in an async task in the child; returns { ok, models }.
local function call_build()
    return child.lua(NORM .. [[
        local catalog = require('slopcode.catalog')
        local task = vim.async.run(function()
            local ok, models = pcall(catalog.build)
            local out = {}
            if ok and type(models) == 'table' then
                for _, m in ipairs(models) do
                    out[#out + 1] = norm(m, m.parser)
                end
            end
            return { ok = ok, models = out }
        end)
        return task:wait()
    ]])
end

local function keys(models)
    local out = {}
    for _, m in ipairs(models) do
        out[#out + 1] = m.key
    end
    return out
end

-----------------------------------------------------------------------
-- Setup / Teardown
-----------------------------------------------------------------------

before_each(function()
    child.restart({ '-u', 'scripts/init.lua' })
    fake.install()
end)

after_each(function()
    child.stop()
end)

-----------------------------------------------------------------------
-- Tests: M.model()
-----------------------------------------------------------------------

describe('catalog.model', function()
    it('resolves name/a with defaults, completions parser, key and endpoint headers', function()
        set_config([[
            config.model = 'ep/a'
            config.endpoints = {
                ep = {
                    url = 'https://example.com/v1',
                    headers = { Authorization = 'Bearer sekrit' },
                    models = function() return { { id = 'a' } } end,
                },
            }
        ]])
        local ret = call_model()
        MiniTest.expect.equality(ret.ok, true)
        local m = ret.model
        MiniTest.expect.equality(m.id, 'a')
        MiniTest.expect.equality(m.name, 'a')
        MiniTest.expect.equality(m.key, 'ep/a')
        MiniTest.expect.equality(m.url, 'https://example.com/v1/chat/completions')
        MiniTest.expect.equality(m.contextWindow, 128000)
        MiniTest.expect.equality(m.maxTokens, 8192)
        MiniTest.expect.equality(m.reasoning, false)
        MiniTest.expect.equality(m.temperature, true)
        MiniTest.expect.equality(m.headers_type, 'table')
        MiniTest.expect.equality(m.headers.Authorization, 'Bearer sekrit')
        MiniTest.expect.equality(ret.has_parser, true)
        MiniTest.expect.equality(m.is_completions, true)
        MiniTest.expect.equality(m.is_responses, false)
        MiniTest.expect.equality(m.parser_suffix, '/chat/completions')
    end)

    it("keeps a row's own limits, flags and input", function()
        set_config([[
            config.model = 'ep/big'
            config.endpoints = {
                ep = {
                    url = 'https://example.com/v1',
                    models = function()
                        return { {
                            id = 'big',
                            name = 'Big Model',
                            contextWindow = 999000,
                            maxTokens = 111,
                            reasoning = true,
                            temperature = false,
                            input = { 'text', 'image' },
                        } }
                    end,
                },
            }
        ]])
        local m = call_model().model
        MiniTest.expect.equality(m.name, 'Big Model')
        MiniTest.expect.equality(m.contextWindow, 999000)
        MiniTest.expect.equality(m.maxTokens, 111)
        MiniTest.expect.equality(m.reasoning, true)
        MiniTest.expect.equality(m.temperature, false)
        MiniTest.expect.equality(m.input[1], 'text')
        MiniTest.expect.equality(m.input[2], 'image')
    end)

    it('applies the endpoint parser to every row and builds /responses urls', function()
        set_config([[
            config.model = 'ep/a'
            config.endpoints = {
                ep = {
                    url = 'https://example.com/v1',
                    parser = require('slopcode.parsers.openai_responses'),
                    models = function() return { { id = 'a' }, { id = 'b' } } end,
                },
            }
        ]])
        local ret = call_model()
        MiniTest.expect.equality(ret.model.url, 'https://example.com/v1/responses')
        MiniTest.expect.equality(ret.model.is_responses, true)
        MiniTest.expect.equality(ret.model.is_completions, false)
        MiniTest.expect.equality(ret.model.parser_suffix, '/responses')
        MiniTest.expect.equality(#call_build().models, 2)
    end)

    it('a parser set on a model row is ignored', function()
        set_config([[
            config.model = 'ep/a'
            config.endpoints = {
                ep = {
                    url = 'https://example.com/v1',
                    models = function()
                        return { { id = 'a', parser = require('slopcode.parsers.openai_responses') } }
                    end,
                },
            }
        ]])
        local ret = call_model()
        MiniTest.expect.equality(ret.model.url, 'https://example.com/v1/chat/completions')
        MiniTest.expect.equality(ret.model.is_completions, true)
    end)

    it('synthesizes an unknown id through resolve() with defaults', function()
        set_config([[
            config.model = 'ep/missing'
            config.endpoints = {
                ep = {
                    url = 'https://example.com/v1',
                    models = function() return { { id = 'seen' } } end,
                },
            }
        ]])
        local m = call_model().model
        MiniTest.expect.equality(m.id, 'missing')
        MiniTest.expect.equality(m.key, 'ep/missing')
        MiniTest.expect.equality(m.url, 'https://example.com/v1/chat/completions')
    end)

    it('returns nil, nil for an unknown endpoint', function()
        set_config([[
            config.model = 'nope/a'
            config.endpoints = { ep = { url = 'https://example.com/v1' } }
        ]])
        local ret = call_model()
        MiniTest.expect.equality(ret.ok, true)
        MiniTest.expect.equality(ret.has_model, false)
        MiniTest.expect.equality(ret.has_parser, false)
        MiniTest.expect.equality(ret.model, nil)
    end)

    it('strips a trailing slash from the endpoint url (request url and reader input)', function()
        set_config([[
            config.model = 'ep/a'
            config.endpoints = {
                ep = {
                    url = 'https://example.com/v1///',
                    models = function(endpoint)
                        _G.__seen_url = endpoint.url
                        return { { id = 'a' } }
                    end,
                },
            }
        ]])
        local m = call_model().model
        MiniTest.expect.equality(m.url, 'https://example.com/v1/chat/completions')
        MiniTest.expect.equality(child.lua_get('_G.__seen_url'), 'https://example.com/v1')
    end)

    it('runs the reader once across two calls and again after invalidate()', function()
        set_config([[
            _G.__calls = 0
            config.model = 'ep/a'
            config.endpoints = {
                ep = {
                    url = 'https://example.com/v1',
                    models = function()
                        _G.__calls = _G.__calls + 1
                        return { { id = 'a' } }
                    end,
                },
            }
        ]])
        call_model()
        call_model()
        MiniTest.expect.equality(child.lua_get('_G.__calls'), 1)
        child.lua("require('slopcode.catalog').invalidate()")
        call_model()
        MiniTest.expect.equality(child.lua_get('_G.__calls'), 2)
    end)

    it('handles a slash in the model id (split on first / only)', function()
        set_config([[
            config.model = 'or/anthropic/claude-3'
            config.endpoints = {
                ['or'] = {
                    url = 'https://openrouter.example.com/v1',
                    models = function() return { { id = 'anthropic/claude-3' } } end,
                },
            }
        ]])
        local ret = call_model()
        MiniTest.expect.equality(ret.ok, true)
        MiniTest.expect.equality(ret.model.id, 'anthropic/claude-3')
        MiniTest.expect.equality(ret.model.key, 'or/anthropic/claude-3')
        MiniTest.expect.equality(ret.model.url, 'https://openrouter.example.com/v1/chat/completions')
        local built = call_build()
        MiniTest.expect.equality(built.ok, true)
        MiniTest.expect.equality(keys(built.models), { 'or/anthropic/claude-3' })
    end)

    it('keeps per-model headers by reference and does not mutate header tables', function()
        set_config([[
            _G.__H_ep = { Authorization = 'Bearer ep', ['X-From'] = 'endpoint' }
            _G.__H_m = function() return { Authorization = 'Bearer m' } end
            _G.__ep_before = 0
            for _ in pairs(_G.__H_ep) do _G.__ep_before = _G.__ep_before + 1 end
            config.model = 'ep/withfn'
            config.endpoints = {
                ep = {
                    url = 'https://example.com/v1',
                    headers = _G.__H_ep,
                    models = function()
                        return {
                            { id = 'withfn', headers = _G.__H_m },
                            { id = 'plain' },
                        }
                    end,
                },
            }
        ]])
        local m = call_model().model
        MiniTest.expect.equality(m.headers_type, 'function')

        child.lua("require('slopcode.config').model = 'ep/plain'")
        local plain = call_model().model
        MiniTest.expect.equality(plain.headers_type, 'table')
        MiniTest.expect.equality(plain.headers.Authorization, 'Bearer ep')

        child.lua([[
            local catalog = require('slopcode.catalog')
            local config = require('slopcode.config')
            local task = vim.async.run(function()
                config.model = 'ep/withfn'
                _G.__fn_same = catalog.model().headers == _G.__H_m
                config.model = 'ep/plain'
                _G.__ep_same = catalog.model().headers == _G.__H_ep
                _G.__ep_after = 0
                for _ in pairs(_G.__H_ep) do
                    _G.__ep_after = _G.__ep_after + 1
                end
            end)
            task:wait()
        ]])
        MiniTest.expect.equality(child.lua_get('_G.__fn_same'), true)
        MiniTest.expect.equality(child.lua_get('_G.__ep_same'), true)
        MiniTest.expect.equality(child.lua_get('_G.__ep_before'), 2)
        MiniTest.expect.equality(child.lua_get('_G.__ep_after'), child.lua_get('_G.__ep_before'))
    end)

    it('ignores an unselected failing endpoint when resolving model()', function()
        set_config([[
            _G.__a_calls = 0
            _G.__b_calls = 0
            config.model = 'aep/x'
            config.endpoints = {
                aep = {
                    url = 'https://a.example.com/v1',
                    models = function()
                        _G.__a_calls = _G.__a_calls + 1
                        return { { id = 'x' } }
                    end,
                },
                bep = {
                    url = 'https://b.example.com/v1',
                    models = function()
                        _G.__b_calls = _G.__b_calls + 1
                        error('boom')
                    end,
                },
            }
        ]])
        local ret = call_model()
        MiniTest.expect.equality(ret.ok, true)
        MiniTest.expect.equality(ret.model.id, 'x')
        MiniTest.expect.equality(ret.model.key, 'aep/x')
        MiniTest.expect.equality(ret.model.url, 'https://a.example.com/v1/chat/completions')
        MiniTest.expect.equality(child.lua_get('_G.__b_calls'), 0)

        local ret2 = call_model()
        MiniTest.expect.equality(ret2.ok, true)
        MiniTest.expect.equality(ret2.model.id, 'x')
        MiniTest.expect.equality(child.lua_get('_G.__b_calls'), 0)
    end)
end)

-----------------------------------------------------------------------
-- Tests: M.build()
-----------------------------------------------------------------------

describe('catalog.build', function()
    it('lists all endpoints sorted by key, skipping bad names/entries and id-less rows', function()
        set_config([[
            config.endpoints = {
                zep = {
                    url = 'https://z.example.com/v1',
                    models = function()
                        return { { id = 'b' }, { name = 'no id' }, { id = 42 }, { id = 'a' } }
                    end,
                },
                aep = {
                    url = 'https://a.example.com/v1',
                    models = function() return { { id = 'c' } } end,
                },
                ['bad/name'] = {
                    url = 'https://bad.example.com/v1',
                    models = function() return { { id = 'x' } } end,
                },
                nourl = {
                    models = function() return { { id = 'y' } } end,
                },
            }
        ]])
        local ret = call_build()
        MiniTest.expect.equality(ret.ok, true)
        MiniTest.expect.equality(keys(ret.models), { 'aep/c', 'zep/a', 'zep/b' })
    end)

    it('a throwing reader yields no models while another endpoint still lists', function()
        set_config([[
            config.endpoints = {
                badep = {
                    url = 'https://bad.example.com/v1',
                    models = function() error('boom') end,
                },
                goodep = {
                    url = 'https://good.example.com/v1',
                    models = function() return { { id = 'x' } } end,
                },
            }
        ]])
        local ret = call_build()
        MiniTest.expect.equality(ret.ok, true)
        MiniTest.expect.equality(keys(ret.models), { 'goodep/x' })
        MiniTest.expect.equality(ret.models[1].url, 'https://good.example.com/v1/chat/completions')
    end)
end)

-----------------------------------------------------------------------
-- Tests: default config (fake curl, no network)
-----------------------------------------------------------------------

describe('catalog with the default config', function()
    it('ollama/llama3 resolves to a /chat/completions url with defaults (curl failure, then canned body)', function()
        -- Default config: model = 'ollama/llama3', endpoints.ollama.url = 'http://localhost:11434/v1',
        -- no custom reader, so the default openai() reader runs against the fake curl.
        fake.set('', '7')
        local failed = call_model()
        MiniTest.expect.equality(failed.ok, true)
        MiniTest.expect.equality(failed.has_model, true)
        MiniTest.expect.equality(failed.model.id, 'llama3')
        MiniTest.expect.equality(failed.model.url, 'http://localhost:11434/v1/chat/completions')
        MiniTest.expect.equality(failed.model.is_completions, true)
        MiniTest.expect.equality(failed.model.contextWindow, 128000)
        MiniTest.expect.equality(failed.model.maxTokens, 8192)
        MiniTest.expect.equality(failed.model.reasoning, false)
        MiniTest.expect.equality(failed.model.temperature, true)

        child.lua("require('slopcode.catalog').invalidate()")
        fake.set('{"data":[{"id":"llama3"}]}')
        local listed = call_model()
        MiniTest.expect.equality(listed.model.id, 'llama3')
        MiniTest.expect.equality(listed.model.url, 'http://localhost:11434/v1/chat/completions')
        MiniTest.expect.equality(listed.model.is_completions, true)
        MiniTest.expect.equality(listed.model.contextWindow, 128000)
        MiniTest.expect.equality(listed.model.maxTokens, 8192)
    end)
end)
