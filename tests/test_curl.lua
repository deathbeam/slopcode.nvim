-- SPDX-License-Identifier: MIT

--- Tests for slopcode.utils.curl module

local child = MiniTest.new_child_neovim()

local fake = require('tests.helpers').fake_curl(child)

--- Run curl.get/post inside async.run + task:wait in the child.
local function run_curl(method, url, opts, env)
    env = env or {}
    fake.set(env.FAKE_CURL_BODY, env.FAKE_CURL_EXIT, env.FAKE_CURL_STDERR, env.FAKE_CURL_STATUS)

    local code = string.format(
        [[
        local async = vim.async
        local curl = require('slopcode.utils.curl')
        local opts = %s
        local task = async.run(function()
            return curl.%s(%s, opts)
        end)
        local result, err = task:wait()
        return { result = result, err = err }
        ]],
        vim.inspect(opts),
        method,
        vim.inspect(url)
    )
    return child.lua(code)
end

before_each(function()
    child.restart({ '-u', 'scripts/init.lua' })
    fake.install()
end)

after_each(function()
    child.stop()
end)

describe('curl get/post', function()
    it('get with json=true decodes a 200 response', function()
        local ret = run_curl('get', 'https://example.com/models', { json = true }, {
            FAKE_CURL_STATUS = '200',
            FAKE_CURL_BODY = '{"hello":"world"}',
        })
        MiniTest.expect.equality(ret.err, nil)
        MiniTest.expect.equality(ret.result.hello, 'world')
    end)

    it('post reports a 404 response as an error', function()
        local ret = run_curl(
            'post',
            'https://example.com/chat',
            { json = true, body = { ping = 1 } },
            { FAKE_CURL_STATUS = '404', FAKE_CURL_BODY = '{"error":"not found"}' }
        )
        MiniTest.expect.equality(ret.result, nil)
        MiniTest.expect.no_equality(ret.err:find('^HTTP 404'), nil)
    end)

    it('get reports a non-zero curl exit with stderr as an error', function()
        local ret = run_curl('get', 'https://example.com/models', { json = true }, {
            FAKE_CURL_EXIT = '7',
            FAKE_CURL_STDERR = 'could not connect',
        })
        MiniTest.expect.equality(ret.result, nil)
        MiniTest.expect.no_equality(ret.err:find('^curl exited 7'), nil)
        MiniTest.expect.no_equality(ret.err:find('could not connect'), nil)
    end)

    it('post without json returns the raw 200 body without the status line', function()
        local ret = run_curl('post', 'https://example.com/chat', {}, {
            FAKE_CURL_STATUS = '200',
            FAKE_CURL_BODY = 'plain body',
        })
        MiniTest.expect.equality(ret.err, nil)
        MiniTest.expect.equality(ret.result, 'plain body')
    end)

    it('cmd for streaming contains no -w', function()
        local has_w = child.lua([[
            local curl = require('slopcode.utils.curl')
            local cmd = curl.cmd('POST', 'https://example.com/chat', { stream = true })
            local found = vim.tbl_contains(cmd.args, '-w')
            cmd:cleanup()
            return found
        ]])
        MiniTest.expect.equality(has_w, false)
    end)
end)
