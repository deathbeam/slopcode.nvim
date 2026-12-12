-- SPDX-License-Identifier: MIT

--- Tests for slopcode.ext.compaction module

local child = MiniTest.new_child_neovim()

local tmp_state

-- Stub api.complete in the child before slopcode.ext.compaction is first
-- required there (it takes api via a top-level require).
local STUB = [[
    package.loaded['slopcode.api'] = {
        complete = function(messages, opts)
            return { choices = { { message = { content = 'summary' } } } }
        end,
        stream = function(messages, tools, opts)
            return { content = 'ok', finish_reason = 'stop' }
        end,
    }
]]

-----------------------------------------------------------------------
-- Setup / Teardown
-----------------------------------------------------------------------

before_each(function()
    tmp_state = vim.fn.tempname()
    vim.env.XDG_STATE_HOME = tmp_state
    child.restart({ '-u', 'scripts/init.lua' })
    child.lua(STUB)
end)

after_each(function()
    child.stop()
    vim.env.XDG_STATE_HOME = nil
    if tmp_state then
        vim.fn.delete(tmp_state, 'rf')
        tmp_state = nil
    end
end)

-----------------------------------------------------------------------
-- Tests: threshold and setup
-----------------------------------------------------------------------

describe('compaction setup', function()
    --- Run the setup() hook on 8 messages of 400 chars (800 tokens at 0.25/char).
    --- @param window integer
    --- @param setup_code string child-nvim Lua run before the hook
    local function compacts_at(window, setup_code)
        return child.lua(string.format(
            [[
            %s
            local messages = {}
            for i = 1, 8 do
                messages[i] = { role = 'user', content = string.rep('a', 400) }
            end
            local pushed = {}
            require('slopcode.events').emit('before_turn', {
                messages = messages,
                model = { contextWindow = %d },
                parser = require('slopcode.parsers.openai_completions'),
                push = function(_, e) pushed[#pushed + 1] = e end,
            })
            return {
                compacted = #pushed > 0,
                n_pushed = #pushed,
            }
        ]],
            setup_code,
            window
        ))
    end

    it('default threshold compacts at 0.75 of the window', function()
        local setup = "require('slopcode.ext.compaction').setup()"
        -- floor(1067 * 0.75) = 800 <= 800 tokens, floor(1068 * 0.75) = 801 > 800
        MiniTest.expect.equality(compacts_at(1067, setup).compacted, true)
        MiniTest.expect.equality(compacts_at(1068, setup).compacted, false)
    end)

    it('setup({ threshold = 0.5 }) registers the hook; a repeat setup() keeps 0.5', function()
        local setup = "require('slopcode.ext.compaction').setup({ threshold = 0.5 })"
            .. " require('slopcode.ext.compaction').setup()"
        -- 800 tokens at window 1500: floor(1500 * 0.5) = 750 triggers, 0.75 would not
        local info = compacts_at(1500, setup)
        MiniTest.expect.equality(info.compacted, true)
        MiniTest.expect.equality(info.n_pushed, 2)
    end)

    it('a later setup({ threshold = 0.99 }) applies', function()
        local setup = "require('slopcode.ext.compaction').setup({ threshold = 0.5 })"
            .. " require('slopcode.ext.compaction').setup({ threshold = 0.99 })"
        -- 800 tokens at window 1500: 0.5 triggers, 0.99 (floor 1485) would not,
        -- so no compaction proves the later setup applied.
        local info = compacts_at(1500, setup)
        MiniTest.expect.equality(info.compacted, false)
        MiniTest.expect.equality(info.n_pushed, 0)
    end)

    it('setup() twice directly registers the hook once', function()
        -- A leading system message survives compaction, leaving the
        -- compacted history (8 messages) still over the count gate, so a
        -- duplicate hook would compact (and push) a second time.
        local info = child.lua([[
            require('slopcode.ext.compaction').setup()
            require('slopcode.ext.compaction').setup()
            local messages = { { role = 'system', content = 'sys' } }
            for i = 1, 9 do
                messages[#messages + 1] = { role = 'user', content = string.rep('hello world ', 20) .. i }
            end
            local pushed = {}
            require('slopcode.events').emit('before_turn', {
                messages = messages,
                model = { contextWindow = 100 },
                parser = require('slopcode.parsers.openai_completions'),
                push = function(_, e) pushed[#pushed + 1] = e.content end,
            })
            local n_compacting = 0
            for _, c in ipairs(pushed) do
                if c == 'Compacting context...' then n_compacting = n_compacting + 1 end
            end
            return { n_compacting = n_compacting, n_pushed = #pushed }
        ]])
        MiniTest.expect.equality(info.n_compacting, 1)
        MiniTest.expect.equality(info.n_pushed, 2)
    end)
end)

-----------------------------------------------------------------------
-- Tests: before_turn
-----------------------------------------------------------------------

describe('compaction before_turn', function()
    it('under the threshold leaves messages untouched and pushes nothing', function()
        local info = child.lua([[
            require('slopcode.ext.compaction').setup()
            local messages = { { role = 'user', content = 'hi' } }
            local pushed = {}
            local ctx = {
                messages = messages,
                model = { contextWindow = 128000 },
                parser = require('slopcode.parsers.openai_completions'),
                push = function(_, e) pushed[#pushed + 1] = e end,
            }
            require('slopcode.events').emit('before_turn', ctx)
            return { same = ctx.messages == messages, n_pushed = #pushed }
        ]])
        MiniTest.expect.equality(info.same, true)
        MiniTest.expect.equality(info.n_pushed, 0)
    end)

    it('over the threshold replaces messages and pushes the two statuses in order', function()
        local info = child.lua([[
            require('slopcode.ext.compaction').setup()
            local messages = {}
            for i = 1, 10 do
                messages[i] = { role = 'user', content = string.rep('hello world ', 20) .. i }
            end
            local pushed = {}
            local ctx = {
                messages = messages,
                model = { contextWindow = 100 },
                parser = require('slopcode.parsers.openai_completions'),
                push = function(_, e) pushed[#pushed + 1] = e end,
            }
            require('slopcode.events').emit('before_turn', ctx)
            return {
                replaced = ctx.messages ~= messages,
                n_messages = #ctx.messages,
                first = ctx.messages[1].content,
                statuses = { pushed[1] and pushed[1].content, pushed[2] and pushed[2].content },
                n_pushed = #pushed,
            }
        ]])
        MiniTest.expect.equality(info.replaced, true)
        MiniTest.expect.equality(info.n_messages, 7) -- summary + 6 recent
        MiniTest.expect.no_equality(info.first:find('[Previous conversation summary]:', 1, true), nil)
        MiniTest.expect.equality(info.statuses, { 'Compacting context...', 'Context compacted' })
        MiniTest.expect.equality(info.n_pushed, 2)
    end)
end)
