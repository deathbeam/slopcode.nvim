-- SPDX-License-Identifier: MIT

--- Tests for slopcode.ext.web extension

local child = MiniTest.new_child_neovim()

-- ext.web shells out to `lynx` via vim.system, not curl, so stub `lynx`
-- on the child's PATH with an env-driven script (same technique as
-- tests/helpers.lua fake_curl for utils/curl).
local fake_dir = vim.fn.tempname()
local fake_lynx_path = fake_dir .. '/lynx'
local SCRIPT = [[#!/bin/sh
printf '%s' "$FAKE_LYNX_BODY"
[ -n "$FAKE_LYNX_STDERR" ] && printf '%s' "$FAKE_LYNX_STDERR" >&2
exit "${FAKE_LYNX_EXIT:-0}"]]

local function install_fake_lynx()
    vim.fn.mkdir(fake_dir, 'p')
    vim.fn.writefile(vim.split(SCRIPT, '\n', { plain = true }), fake_lynx_path)
    vim.fn.setfperm(fake_lynx_path, 'rwxr-xr-x')
    child.fn.setenv('PATH', fake_dir .. ':' .. child.fn.getenv('PATH'))
end

local function set_fake(body, exit_code, stderr)
    child.fn.setenv('FAKE_LYNX_BODY', body or '')
    child.fn.setenv('FAKE_LYNX_EXIT', exit_code or '')
    child.fn.setenv('FAKE_LYNX_STDERR', stderr or '')
end

--- Run the fetch handler inside async.run + pcall in the child.
--- Returns: { ok = boolean, result = string }
local function run_fetch(args)
    return child.lua(string.format(
        [[
        local async = vim.async
        require('slopcode.ext.web').setup()
        local handler = require('slopcode.config').tools.fetch.handler
        local args = %s
        local task = async.run(function()
            local ok, result = pcall(handler, args)
            return ok, result
        end)
        local ok, result = task:wait()
        return { ok = ok, result = result }
    ]],
        vim.inspect(args)
    ))
end

before_each(function()
    child.restart({ '-u', 'scripts/init.lua' })
    install_fake_lynx()
    set_fake('', '0', '')
end)

after_each(function()
    child.stop()
end)

describe('fetch setup', function()
    it('setup registers config.tools.fetch', function()
        local info = child.lua([[
            require('slopcode.ext.web').setup()
            local tool = require('slopcode.config').tools.fetch
            return {
                snippet = tool and tool.promptSnippet,
                has_handler = tool ~= nil and type(tool.handler) == 'function',
            }
        ]])
        MiniTest.expect.equality(info.snippet, 'Fetch a webpage')
        MiniTest.expect.equality(info.has_handler, true)
    end)
end)

describe('fetch handler', function()
    it('returns the fetched page text on success', function()
        set_fake('hello from fetch\n', '0', '')
        local ret = run_fetch({ label = 'fetch example', url = 'https://example.com/' })
        MiniTest.expect.equality(ret.ok, true)
        MiniTest.expect.equality(ret.result, 'hello from fetch')
    end)

    it('reports lynx stderr as an error on failure', function()
        set_fake('', '1', 'lynx boom')
        local ret = run_fetch({ label = 'fetch example', url = 'https://example.com/' })
        MiniTest.expect.equality(ret.ok, false)
        MiniTest.expect.no_equality(ret.result:find('lynx boom', 1, true), nil)
    end)
end)
