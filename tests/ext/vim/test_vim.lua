-- SPDX-License-Identifier: MIT

--- Tests for slopcode tool handlers

local child = MiniTest.new_child_neovim()

-----------------------------------------------------------------------
-- Helpers
-----------------------------------------------------------------------

--- Run the vim tool handler inside async.run + pcall
--- Returns: ok, result  (ok from pcall, result is the handler return or error string)
local function run_handler(args)
    local code = string.format(
        [[
        require('slopcode.ext.vim').setup()
        local tool = require('slopcode.config').tools.vim
        local task = vim.async.run(function()
            local ok, result = pcall(tool.handler, %s)
            return ok, result
        end)
        local ok, result = task:wait(10000)
        return { ok = ok, result = result }
    ]],
        vim.inspect(args)
    )
    local ret = child.lua(code)
    return ret.ok, ret.result
end

-----------------------------------------------------------------------
-- Setup / Teardown
-----------------------------------------------------------------------

before_each(function()
    child.restart({ '-u', 'scripts/init.lua' })
end)

after_each(function()
    child.stop()
end)

-----------------------------------------------------------------------
-- Tests: vim tool
-----------------------------------------------------------------------

describe('vim tool', function()
    it('executes a vim command and returns output', function()
        local ok, result = run_handler({ command = "echo 'hi'" })
        MiniTest.expect.equality(ok, true)
        MiniTest.expect.no_equality(result:find('hi'), nil)
    end)
end)
