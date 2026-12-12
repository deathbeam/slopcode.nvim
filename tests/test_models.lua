-- SPDX-License-Identifier: MIT

--- Tests for slopcode.models readers (via a fake `curl` on PATH)

local child = MiniTest.new_child_neovim()

local fake = require('tests.helpers').fake_curl(child)

local EP = "{ url = 'https://example.com/v1' }"

local READERS = {
    "require('slopcode.models.openai')",
    "require('slopcode.models.openrouter')",
    "require('slopcode.models.opencode')",
    "require('slopcode.models.mistral')",
    "require('slopcode.models.litellm')",
}

-----------------------------------------------------------------------
-- Helpers
-----------------------------------------------------------------------

--- Run `reader_lua(endpoint_lua)` inside async.run + pcall in the child; returns the models.
local function run_reader(reader_lua, endpoint_lua)
    local ret = child.lua(string.format(
        [[
        local async = vim.async
        local models = require('slopcode.models')
        local reader = %s
        local endpoint = %s
        local task = async.run(function()
            local ok, result = pcall(function()
                return reader(endpoint)
            end)
            return { ok = ok, result = result }
        end)
        return task:wait()
    ]],
        reader_lua,
        endpoint_lua
    ))
    MiniTest.expect.equality(ret.ok, true)
    return ret.result
end

local function fetch(reader_lua, body)
    fake.set(body)
    return run_reader(reader_lua, EP)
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
-- Tests: openai
-----------------------------------------------------------------------

describe('openai reader', function()
    it('maps id/name and vLLM/llama.cpp context fields, skipping entries without id', function()
        local models = fetch(
            "require('slopcode.models.openai')",
            [[
            {"object":"list","data":[
                {"id":"vendor/model-1.2:fast","object":"model","owned_by":"x"},
                {"id":"vllm-model","name":"Pretty VLLM","object":"model","max_model_len":131072},
                {"id":"local/gguf","meta":{"n_ctx_train":32768}},
                {"object":"model"}
            ]}]]
        )
        MiniTest.expect.equality(#models, 3)
        MiniTest.expect.equality(models[1].id, 'vendor/model-1.2:fast')
        MiniTest.expect.equality(models[1].name, 'vendor/model-1.2:fast')
        MiniTest.expect.equality(models[1].contextWindow, nil)
        MiniTest.expect.equality(models[2].name, 'Pretty VLLM')
        MiniTest.expect.equality(models[2].contextWindow, 131072)
        MiniTest.expect.equality(models[3].id, 'local/gguf')
        MiniTest.expect.equality(models[3].contextWindow, 32768)
    end)
end)

-----------------------------------------------------------------------
-- Tests: openrouter
-----------------------------------------------------------------------

describe('openrouter reader', function()
    it('maps fields and skips models without tools and deprecated models', function()
        local models = fetch(
            "require('slopcode.models.openrouter')",
            [[
            {"data":[
                {"id":"openai/gpt-x","name":"GPT X","context_length":128000,
                 "architecture":{"input_modalities":["text","image"]},
                 "top_provider":{"max_completion_tokens":4096},
                 "supported_parameters":["tools","reasoning","temperature"],"status":"active"},
                {"id":"no/tools","supported_parameters":["reasoning"]},
                {"id":"old/model","status":"deprecated","supported_parameters":["tools"]},
                {"id":"plain/model","supported_parameters":["tools"]}
            ]}]]
        )
        MiniTest.expect.equality(#models, 2)
        MiniTest.expect.equality(models[1].id, 'openai/gpt-x')
        MiniTest.expect.equality(models[1].name, 'GPT X')
        MiniTest.expect.equality(models[1].contextWindow, 128000)
        MiniTest.expect.equality(models[1].maxTokens, 4096)
        MiniTest.expect.equality(models[1].input[1], 'text')
        MiniTest.expect.equality(models[1].input[2], 'image')
        MiniTest.expect.equality(models[1].reasoning, true)
        MiniTest.expect.equality(models[1].temperature, true)
        MiniTest.expect.equality(models[2].id, 'plain/model')
        MiniTest.expect.equality(models[2].reasoning, false)
        MiniTest.expect.equality(models[2].temperature, false)
    end)
end)

-----------------------------------------------------------------------
-- Tests: opencode
-----------------------------------------------------------------------

describe('opencode reader', function()
    it('maps the Zen data[] shape and skips no-tools and deprecated models', function()
        local models = fetch(
            "require('slopcode.models.opencode')",
            [[
            {"object":"list","data":[
                {"id":"big-pickle","name":"Big Pickle",
                 "capabilities":{"tools":{"supported":true},"reasoning":{"supported":true}},
                 "limit":{"context":200000,"output":32000}},
                {"id":"embed-1",
                 "capabilities":{"tools":{"supported":false},"reasoning":{"supported":false}},
                 "limit":{"context":1000,"output":100}},
                {"id":"old-1","status":"deprecated",
                 "capabilities":{"tools":{"supported":true}},
                 "limit":{"context":1,"output":2}}
            ]}]]
        )
        MiniTest.expect.equality(#models, 1)
        MiniTest.expect.equality(models[1].id, 'big-pickle')
        MiniTest.expect.equality(models[1].name, 'Big Pickle')
        MiniTest.expect.equality(models[1].contextWindow, 200000)
        MiniTest.expect.equality(models[1].maxTokens, 32000)
        MiniTest.expect.equality(models[1].reasoning, true)
    end)

    it('also maps the models[]/limits shape with boolean reasoning', function()
        local models = fetch(
            "require('slopcode.models.opencode')",
            [[
            {"models":[
                {"id":"plain-1","capabilities":{"tools":{"supported":true},"reasoning":false},
                 "limits":{"context":5000,"output":500}}
            ]}]]
        )
        MiniTest.expect.equality(#models, 1)
        MiniTest.expect.equality(models[1].id, 'plain-1')
        MiniTest.expect.equality(models[1].name, 'plain-1')
        MiniTest.expect.equality(models[1].contextWindow, 5000)
        MiniTest.expect.equality(models[1].maxTokens, 500)
        MiniTest.expect.equality(models[1].reasoning, false)
    end)
end)

-----------------------------------------------------------------------
-- Tests: mistral
-----------------------------------------------------------------------

describe('mistral reader', function()
    it('maps capabilities/max_context_length and skips function_calling=false', function()
        local models = fetch(
            "require('slopcode.models.mistral')",
            [[
            {"object":"list","data":[
                {"id":"mistral-large","name":"Mistral Large","max_context_length":262144,
                 "capabilities":{"function_calling":true,"reasoning":true,"completion_chat":true}},
                {"id":"mistral-embed","capabilities":{"function_calling":false,"reasoning":false}},
                {"id":"mistral-no-caps"}
            ]}]]
        )
        MiniTest.expect.equality(#models, 2)
        MiniTest.expect.equality(models[1].id, 'mistral-large')
        MiniTest.expect.equality(models[1].name, 'Mistral Large')
        MiniTest.expect.equality(models[1].contextWindow, 262144)
        MiniTest.expect.equality(models[1].reasoning, true)
        MiniTest.expect.equality(models[2].id, 'mistral-no-caps')
        MiniTest.expect.equality(models[2].reasoning, nil)
    end)
end)

-----------------------------------------------------------------------
-- Tests: litellm
-----------------------------------------------------------------------

describe('litellm reader', function()
    it('maps /model/info fields and skips supports_function_calling=false', function()
        local models = fetch(
            "require('slopcode.models.litellm')",
            [[
            {"data":[
                {"model_name":"gpt-x","model_info":{"max_input_tokens":128000,"max_tokens":128000,"max_output_tokens":16384,
                 "supports_function_calling":true,"supports_reasoning":true}},
                {"model_name":"embed-x","model_info":{"supports_function_calling":false,"max_input_tokens":1000}},
                {"model_name":"plain-x","model_info":{"max_output_tokens":2048}}
            ]}]]
        )
        MiniTest.expect.equality(#models, 2)
        MiniTest.expect.equality(models[1].id, 'gpt-x')
        MiniTest.expect.equality(models[1].name, 'gpt-x')
        MiniTest.expect.equality(models[1].contextWindow, 128000)
        MiniTest.expect.equality(models[1].maxTokens, 16384)
        MiniTest.expect.equality(models[1].reasoning, true)
        MiniTest.expect.equality(models[2].id, 'plain-x')
        MiniTest.expect.equality(models[2].maxTokens, 2048)
        MiniTest.expect.equality(models[2].reasoning, nil)
    end)
end)

-----------------------------------------------------------------------
-- Tests: failure handling
-----------------------------------------------------------------------

describe('failure handling', function()
    it('returns {} on curl failure for every reader', function()
        for _, reader_lua in ipairs(READERS) do
            fake.set('{"data":[]}', '7')
            local models = run_reader(reader_lua, EP)
            MiniTest.expect.equality(#models, 0)
        end
    end)

    it('returns {} on a wrong-shaped or non-JSON body for every reader', function()
        for _, body in ipairs({ '{"unexpected":true}', 'not json' }) do
            for _, reader_lua in ipairs(READERS) do
                fake.set(body)
                local models = run_reader(reader_lua, EP)
                MiniTest.expect.equality(#models, 0)
            end
        end
    end)

    it('returns {} when the headers function throws', function()
        fake.set('{"data":[{"id":"m1"}]}')
        local models = run_reader(
            "require('slopcode.models.openai')",
            [[
            { url = 'https://example.com/v1', headers = function() error('boom') end }
        ]]
        )
        MiniTest.expect.equality(#models, 0)
    end)
end)

-----------------------------------------------------------------------
-- Tests: request URL and headers
-----------------------------------------------------------------------

describe('request URL and headers', function()
    it('requests <url>/models with table headers, stripping a trailing slash', function()
        fake.set('{"data":[{"id":"m1"}]}')
        run_reader(
            "require('slopcode.models.openai')",
            [[
            { url = 'https://example.com/v1/', headers = { Authorization = 'Bearer sekrit' } }
        ]]
        )
        local args = fake.args()
        MiniTest.expect.no_equality(args:find('https://example.com/v1/models', 1, true), nil)
        MiniTest.expect.equality(args:find('v1//models', 1, true), nil)
        MiniTest.expect.no_equality(args:find('Authorization: Bearer sekrit', 1, true), nil)
        MiniTest.expect.no_equality(args:find('--max-time\n30', 1, true), nil)
    end)

    it('requests <url>/model/info for litellm with function headers', function()
        fake.set('{"data":[]}')
        run_reader(
            "require('slopcode.models.litellm')",
            [[
            { url = 'https://example.com/v1',
              headers = function() return { Authorization = 'Bearer fnkey' } end }
        ]]
        )
        local args = fake.args()
        MiniTest.expect.no_equality(args:find('https://example.com/v1/model/info', 1, true), nil)
        MiniTest.expect.no_equality(args:find('Authorization: Bearer fnkey', 1, true), nil)
    end)
end)

-----------------------------------------------------------------------
-- Tests: M.map
-----------------------------------------------------------------------

describe('M.map', function()
    it('mutates models through fn and drops models where fn returns nil', function()
        fake.set('{"data":[{"id":"keep-1"},{"id":"drop-me"},{"id":"keep-2"}]}')
        local models = run_reader(
            [[models.map(require('slopcode.models.openai'), function(m)
                if m.id == 'drop-me' then return nil end
                m.name = 'Renamed ' .. m.id
                return m
            end)]],
            EP
        )
        MiniTest.expect.equality(#models, 2)
        MiniTest.expect.equality(models[1].id, 'keep-1')
        MiniTest.expect.equality(models[1].name, 'Renamed keep-1')
        MiniTest.expect.equality(models[2].id, 'keep-2')
        MiniTest.expect.equality(models[2].name, 'Renamed keep-2')
    end)
end)
