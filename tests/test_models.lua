-- SPDX-License-Identifier: MIT

--- Tests for slopcode.models.list (via the litellm sidecar and a fake
--- `litellm` package on PYTHONPATH), the manual openai listing (pure
--- checks + a local 127.0.0.1 server), M.map, and catalog's default listing.

local child = MiniTest.new_child_neovim()

local fake = require('tests.helpers').fake_litellm(child)
local server = require('tests.helpers').fake_models_server()

-----------------------------------------------------------------------
-- Helpers
-----------------------------------------------------------------------

--- Run `lister_lua(endpoint_lua)` inside async.run + pcall in the child.
local function run_lister(lister_lua, endpoint_lua)
    local ret = child.lua(string.format(
        [[
        local models = require('slopcode.models')
        local lister = %s
        local endpoint = %s
        local task = vim.async.run(function()
            local ok, result = pcall(function()
                return lister(endpoint)
            end)
            return { ok = ok, result = result }
        end)
        return task:wait(10000)
    ]],
        lister_lua,
        endpoint_lua
    ))
    MiniTest.expect.equality(ret.ok, true)
    return ret.result
end

local function run_list(endpoint_lua)
    return run_lister("require('slopcode.models').list", endpoint_lua)
end

--- Python interpreter that can import httpx (a litellm dependency), for
--- the local-server test: the probe venv if present, else system python3.
--- @return string?
local function httpx_python()
    local venv = vim.fn.fnamemodify('.pi/litellm-probe/venv/bin/python', ':p')
    if vim.fn.executable(venv) == 1 then
        return venv
    end
    local res = vim.system({ 'python3', '-c', 'import httpx' }, { text = true }):wait()
    if res.code == 0 then
        return 'python3'
    end
    return nil
end

--- Call api.models(request_lua) in the child; returns { models? } | { error? }.
local function run_api_models(request_lua)
    return child.lua(string.format(
        [[
        local task = vim.async.run(function()
            return require('slopcode.api').models(%s)
        end)
        return task:wait(10000)
    ]],
        request_lua
    ))
end

--- The sidecar `models` calls recorded by the fake litellm.
local function models_records()
    local out = {}
    for _, r in ipairs(fake.records()) do
        if r._op == 'models' then
            out[#out + 1] = r
        end
    end
    return out
end

-- Non-openai provider: listing goes through litellm.get_valid_models (fake).
-- The openai manual listing is covered by the describes at the bottom.
local EP = "{ url = 'https://example.com/v1', provider = 'anthropic' }"

-----------------------------------------------------------------------
-- Setup / Teardown
-----------------------------------------------------------------------

before_each(function()
    child.restart({ '-u', 'scripts/init.lua' })
    fake.install()
end)

after_each(function()
    server.stop()
    child.stop()
end)

-----------------------------------------------------------------------
-- Tests: M.list
-----------------------------------------------------------------------

describe('models.list', function()
    it('maps sidecar metadata, drops no-tools models, and keeps unknown ids bare', function()
        local models = run_list(EP)
        -- embed-x (supports_function_calling=false) is dropped by the sidecar
        MiniTest.expect.equality(#models, 3)
        MiniTest.expect.equality(models[1].id, 'gpt-x')
        MiniTest.expect.equality(models[1].name, 'gpt-x')
        MiniTest.expect.equality(models[1].contextWindow, 128000)
        -- max_output_tokens wins over max_tokens (999999 in the fake)
        MiniTest.expect.equality(models[1].maxTokens, 16384)
        MiniTest.expect.equality(models[2].id, 'plain-x')
        MiniTest.expect.equality(models[2].contextWindow, nil)
        MiniTest.expect.equality(models[2].maxTokens, 2048)
        -- unknown to get_model_info: kept, with no metadata, slash id intact
        MiniTest.expect.equality(models[3].id, 'vendor/custom-1')
        MiniTest.expect.equality(models[3].name, 'vendor/custom-1')
        MiniTest.expect.equality(models[3].contextWindow, nil)
        MiniTest.expect.equality(models[3].maxTokens, nil)
    end)

    it('sends provider/api_base/headers to the sidecar, moving Bearer auth to api_key', function()
        run_list([[
            { url = 'https://example.com/v1/', provider = 'anthropic',
              headers = { Authorization = 'Bearer sekrit', ['X-Test'] = '1' } }
        ]])
        local records = models_records()
        MiniTest.expect.equality(#records, 1)
        local rec = records[1]
        MiniTest.expect.equality(rec.check_provider_endpoint, true)
        MiniTest.expect.equality(rec.custom_llm_provider, 'anthropic')
        MiniTest.expect.equality(rec.api_base, 'https://example.com/v1')
        MiniTest.expect.equality(rec.api_key, 'sekrit')
        MiniTest.expect.equality((rec.extra_headers or {}).Authorization, nil)
        MiniTest.expect.equality(rec.extra_headers['X-Test'], '1')
    end)

    it('resolves function headers on the get_valid_models path', function()
        run_list([[
            { url = 'https://example.com/v1', provider = 'anthropic',
              headers = function() return { Authorization = 'Bearer fnkey' } end }
        ]])
        local records = models_records()
        MiniTest.expect.equality(#records, 1)
        MiniTest.expect.equality(records[1].custom_llm_provider, 'anthropic')
        MiniTest.expect.equality(records[1].api_key, 'fnkey')
    end)
end)

-----------------------------------------------------------------------
-- Tests: failure handling (never throws, returns {})
-----------------------------------------------------------------------

describe('failure handling', function()
    it('returns {} when the sidecar listing errors', function()
        local models = run_list("{ url = 'https://bad.example.com/v1', provider = 'anthropic' }")
        MiniTest.expect.equality(#models, 0)
    end)

    it('returns {} when the fake litellm is told to fail listing', function()
        child.fn.setenv('SLOPECODE_FAKE_LITELLM_MODELS_ERROR', '1')
        local models = run_list(EP)
        MiniTest.expect.equality(#models, 0)
    end)

    it('returns {} when the headers function throws', function()
        local models = run_list([[
            { url = 'https://example.com/v1', headers = function() error('boom') end }
        ]])
        MiniTest.expect.equality(#models, 0)
    end)

    it('returns {} for a missing or non-string url', function()
        MiniTest.expect.equality(#run_list('{}'), 0)
        MiniTest.expect.equality(#run_list('{ url = 42 }'), 0)
    end)
end)

-----------------------------------------------------------------------
-- Tests: catalog metadata through the default reader
-----------------------------------------------------------------------

describe('catalog with the default reader', function()
    local function catalog_model()
        return child.lua([[
            local config = require('slopcode.config')
            config.endpoints = { ep = { url = 'https://example.com/v1', provider = 'anthropic' } }
            require('slopcode.catalog').invalidate()
            local task = vim.async.run(function()
                local ok, m = pcall(require('slopcode.catalog').model)
                if not ok or not m then
                    return { ok = ok, model = nil }
                end
                return {
                    ok = ok,
                    model = {
                        id = m.id,
                        key = m.key,
                        contextWindow = m.contextWindow,
                        maxTokens = m.maxTokens,
                    },
                }
            end)
            return task:wait(10000)
        ]])
    end

    it('keeps listed metadata and fills catalog defaults for bare models', function()
        child.lua("require('slopcode.config').model = 'ep/gpt-x'")
        local ret = catalog_model()
        MiniTest.expect.equality(ret.ok, true)
        MiniTest.expect.equality(ret.model.id, 'gpt-x')
        MiniTest.expect.equality(ret.model.key, 'ep/gpt-x')
        MiniTest.expect.equality(ret.model.contextWindow, 128000)
        MiniTest.expect.equality(ret.model.maxTokens, 16384)

        child.lua("require('slopcode.config').model = 'ep/plain-x'")
        local plain = catalog_model()
        MiniTest.expect.equality(plain.model.id, 'plain-x')
        MiniTest.expect.equality(plain.model.contextWindow, 128000)
        MiniTest.expect.equality(plain.model.maxTokens, 2048)

        child.lua("require('slopcode.config').model = 'ep/vendor/custom-1'")
        local custom = catalog_model()
        MiniTest.expect.equality(custom.model.id, 'vendor/custom-1')
        MiniTest.expect.equality(custom.model.contextWindow, 128000)
        MiniTest.expect.equality(custom.model.maxTokens, 8192)
    end)
end)

-----------------------------------------------------------------------
-- Tests: M.map
-----------------------------------------------------------------------

describe('M.map', function()
    it('mutates models through fn and drops models where fn returns nil', function()
        local models = run_lister(
            [[models.map(models.list, function(m)
                if m.id == 'plain-x' then return nil end
                m.name = 'Renamed ' .. m.id
                return m
            end)]],
            EP
        )
        MiniTest.expect.equality(#models, 2)
        MiniTest.expect.equality(models[1].id, 'gpt-x')
        MiniTest.expect.equality(models[1].name, 'Renamed gpt-x')
        MiniTest.expect.equality(models[2].id, 'vendor/custom-1')
        MiniTest.expect.equality(models[2].name, 'Renamed vendor/custom-1')
    end)
end)

-----------------------------------------------------------------------
-- Tests: manual openai listing, URL/headers as a pure function
-----------------------------------------------------------------------

describe('manual openai listing (pure)', function()
    it('builds the path-prefixed URL, sends api_key as bearer, and parses both shapes', function()
        local script = vim.fn.fnamemodify('tests/fixtures/check_openai_models.py', ':p')
        local res = vim.system({ 'python3', script }, { text = true }):wait()
        MiniTest.expect.equality(res.stderr, '')
        MiniTest.expect.equality(res.code, 0)
        local out = vim.json.decode(res.stdout)

        local data_case = out.data_case
        MiniTest.expect.equality(data_case.ids, { 'gpt-x', 'plain-x' })
        MiniTest.expect.equality(#data_case.seen, 1)
        MiniTest.expect.equality(data_case.seen[1].url, 'https://openrouter.ai/api/v1/models')
        MiniTest.expect.equality(data_case.seen[1].timeout, 15)
        MiniTest.expect.equality(data_case.seen[1].headers, { Authorization = 'Bearer sekrit', ['X-Custom'] = '1' })

        local bare_case = out.bare_case
        MiniTest.expect.equality(bare_case.ids, { 'a', 'b' })
        MiniTest.expect.equality(bare_case.seen[1].url, 'http://127.0.0.1:9/v1/models')
        MiniTest.expect.equality(bare_case.seen[1].headers, { Authorization = 'Basic zz' })

        MiniTest.expect.no_equality(out.unauthorized.error:find('HTTP 401', 1, true), nil)
        MiniTest.expect.no_equality(out.unauthorized.error:find('unauthorized', 1, true), nil)
        MiniTest.expect.no_equality(out.bad_json.error:find('bad JSON', 1, true), nil)
        MiniTest.expect.no_equality(out.bad_shape.error:find('unexpected models payload shape', 1, true), nil)
        MiniTest.expect.no_equality(out.no_base.error:find('api_base is required', 1, true), nil)
        MiniTest.expect.equality(out.no_base.seen, {})
        MiniTest.expect.no_equality(out.empty_base.error:find('api_base is required', 1, true), nil)
    end)
end)

-----------------------------------------------------------------------
-- Tests: manual openai listing against a local 127.0.0.1 server
-----------------------------------------------------------------------

describe('manual openai listing (local server)', function()
    it('honours the api_base path, sends custom+bearer headers, and surfaces a 401', function()
        -- The sidecar's openai branch needs httpx (a litellm dependency); the
        -- fake-litellm test interpreter may not have it, so only run the live
        -- server check when an httpx-capable python is available. URL/header
        -- building is covered unconditionally by the pure test above.
        local py = httpx_python()
        if not py then
            return
        end
        child.lua(string.format("require('slopcode.config').python = %q", py))
        local port = server.start()
        local base = 'http://127.0.0.1:' .. port

        -- provider omitted: models.list defaults to openai (manual listing).
        -- api_base path /api/v1 must be preserved (litellm would drop it).
        local models = run_list(
            string.format(
                "{ url = '%s/api/v1', headers = { Authorization = 'Bearer sekrit', ['X-Custom'] = 'yes1' } }",
                base
            )
        )
        -- embed-x dropped by fake get_model_info enrichment; vendor bare
        MiniTest.expect.equality(#models, 2)
        MiniTest.expect.equality(models[1].id, 'gpt-x')
        MiniTest.expect.equality(models[1].contextWindow, 128000)
        MiniTest.expect.equality(models[1].maxTokens, 16384)
        MiniTest.expect.equality(models[2].id, 'vendor/custom-1')
        MiniTest.expect.equality(models[2].contextWindow, nil)
        -- manual path: fake get_valid_models was not called
        MiniTest.expect.equality(models_records(), {})

        local reqs = server.requests()
        MiniTest.expect.equality(#reqs, 1)
        MiniTest.expect.equality(reqs[1].path, '/api/v1/models')
        MiniTest.expect.equality(reqs[1].headers.Authorization, 'Bearer sekrit')
        MiniTest.expect.equality(reqs[1].headers['X-Custom'], 'yes1')

        -- bare-list payload shape
        local bare = run_list(string.format("{ url = '%s/bare/v1' }", base))
        MiniTest.expect.equality(#bare, 2)
        MiniTest.expect.equality(bare[1].id, 'plain-x')
        MiniTest.expect.equality(bare[1].maxTokens, 2048)
        MiniTest.expect.equality(bare[2].id, 'str-id')

        -- 401: api.models surfaces status+excerpt; models.list swallows to {}
        local r = run_api_models(
            string.format("{ provider = 'openai', api_base = '%s/api/v1', api_key = 'bad-token' }", base)
        )
        MiniTest.expect.no_equality(r.error, nil)
        MiniTest.expect.no_equality(r.error:find('401', 1, true), nil)
        MiniTest.expect.no_equality(r.error:find('unauthorized', 1, true), nil)
        local denied =
            run_list(string.format("{ url = '%s/api/v1', headers = { Authorization = 'Bearer bad-token' } }", base))
        MiniTest.expect.equality(#denied, 0)
    end)
end)
