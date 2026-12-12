-- SPDX-License-Identifier: MIT

--- Tests for slopcode.headers helpers and api header handling

local headers = require('slopcode.headers')
local child = MiniTest.new_child_neovim()

local fake = require('tests.helpers').fake_curl(child)

-----------------------------------------------------------------------
-- Tests: headers.bearer
-----------------------------------------------------------------------

describe('headers.bearer', function()
    it('returns a Bearer header from the env var', function()
        vim.fn.setenv('SLOPECODE_TEST_HEADERS_TOKEN_SET', 'secret123')
        local out = headers.bearer('SLOPECODE_TEST_HEADERS_TOKEN_SET')()
        MiniTest.expect.equality(out.Authorization, 'Bearer secret123')
    end)

    it('returns a bare Bearer prefix when the env var is unset', function()
        local out = headers.bearer('SLOPECODE_TEST_HEADERS_TOKEN_UNSET_XYZ')()
        MiniTest.expect.equality(out.Authorization, 'Bearer ')
    end)
end)

-----------------------------------------------------------------------
-- Tests: headers.merge
-----------------------------------------------------------------------

describe('headers.merge', function()
    it('passes messages through to functions (dot call)', function()
        local messages = { { role = 'user', content = 'hi' } }
        local seen
        local merged = headers.merge(function(m)
            seen = m
            return { A = '1' }
        end, { B = '2' })
        local out = merged(messages)
        MiniTest.expect.equality(seen, messages)
        MiniTest.expect.equality(out.A, '1')
        MiniTest.expect.equality(out.B, '2')
    end)

    it('later parts override earlier keys', function()
        local out = headers.merge({ A = '1', B = '1' }, function()
            return { B = '2', C = '3' }
        end, { C = '4' })({})
        MiniTest.expect.equality(out.A, '1')
        MiniTest.expect.equality(out.B, '2')
        MiniTest.expect.equality(out.C, '4')
    end)

    it('skips nil and non-table parts and results', function()
        local out = headers.merge(
            nil,
            { A = '1' },
            function()
                return nil
            end,
            'nope',
            function()
                return 42
            end,
            nil,
            { B = '2' }
        )({})
        MiniTest.expect.equality(out.A, '1')
        MiniTest.expect.equality(out.B, '2')
        local count = 0
        for _ in pairs(out) do
            count = count + 1
        end
        MiniTest.expect.equality(count, 2)
    end)

    it('returns an empty table with no parts', function()
        local out = headers.merge()({})
        MiniTest.expect.equality(next(out), nil)
    end)
end)

-----------------------------------------------------------------------
-- Tests: api.complete headers
-----------------------------------------------------------------------

describe('api.complete headers', function()
    before_each(function()
        child.restart({ '-u', 'scripts/init.lua' })
        fake.install()
        fake.set('{"ok":true}')
        child.fn.setenv('SLOPECODE_TEST_HEADERS_API_TOKEN', 'api-secret')
    end)

    after_each(function()
        child.stop()
    end)

    it('does not mutate a static headers table', function()
        child.lua([[
            local api = require('slopcode.api')
            local hdr = require('slopcode.headers').bearer('SLOPECODE_TEST_HEADERS_API_TOKEN')()
            _G._hdr_table = hdr
            local messages = { { role = 'user', content = 'hi' } }
            local task = vim.async.run(function()
                local ok, res = pcall(api.complete, messages, {
                    model = { id = 'm', url = 'http://x/v1/chat/completions', headers = hdr },
                    parser = require('slopcode.parsers.openai_completions'),
                })
                _G._hdr_ok, _G._hdr_res = ok, res
            end)
            task:wait()
        ]])
        MiniTest.expect.equality(child.lua_get('_G._hdr_ok'), true)
        MiniTest.expect.equality(child.lua_get("_G._hdr_table['Content-Type'] == nil"), true)
        MiniTest.expect.equality(child.lua_get('_G._hdr_table.Authorization'), 'Bearer api-secret')
        local args = fake.args()
        MiniTest.expect.no_equality(args:find('Content-Type: application/json', 1, true), nil)
        MiniTest.expect.no_equality(args:find('Authorization: Bearer api-secret', 1, true), nil)
    end)

    it('dot-calls function headers with messages', function()
        child.lua([[
            local api = require('slopcode.api')
            _G._hdr_messages = { { role = 'user', content = 'hi' } }
            local fn = function(m)
                _G._hdr_seen = m
                _G._hdr_seen_is_messages = (m == _G._hdr_messages)
                return { Authorization = 'Bearer fn-secret' }
            end
            local task = vim.async.run(function()
                local ok, res = pcall(api.complete, _G._hdr_messages, {
                    model = { id = 'm', url = 'http://x/v1/chat/completions', headers = fn },
                    parser = require('slopcode.parsers.openai_completions'),
                })
                _G._hdr_ok, _G._hdr_res = ok, res
            end)
            task:wait()
        ]])
        MiniTest.expect.equality(child.lua_get('_G._hdr_ok'), true)
        MiniTest.expect.equality(child.lua_get('_G._hdr_seen_is_messages'), true)
        MiniTest.expect.equality(child.lua_get('_G._hdr_seen[1].role'), 'user')
        local args = fake.args()
        MiniTest.expect.no_equality(args:find('Content-Type: application/json', 1, true), nil)
        MiniTest.expect.no_equality(args:find('Authorization: Bearer fn-secret', 1, true), nil)
    end)
end)
