-- SPDX-License-Identifier: MIT

--- Tests for slopcode.ext.context extension
---
--- Tests context file resolution via the before_turn handler registered by setup().
--- Uses child Neovim because the handler calls vim.fn and async fs helpers.

local child = MiniTest.new_child_neovim()

-----------------------------------------------------------------------
-- Helpers
-----------------------------------------------------------------------

local tmp_state

local function load_config()
    child.lua("require('slopcode.config')")
end

--- Write content to a temp file using vim.fn.writefile
local function write_temp(path, content)
    local lines = vim.split(content, '\n', { plain = true })
    child.lua(string.format("vim.fn.writefile(%s, '%s')", vim.inspect(lines), path))
end

-----------------------------------------------------------------------
-- Setup / Teardown
-----------------------------------------------------------------------

before_each(function()
    tmp_state = vim.fn.tempname()
    vim.env.XDG_STATE_HOME = tmp_state
    child.restart({ '-u', 'scripts/init.lua' })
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
-- Tests: context file resolution (ext.context)
-----------------------------------------------------------------------

describe('prompt context file resolution', function()
    --- Run the handler registered by setup() with a capturing fake ctx.
    --- @param paths string[]
    --- @return string section_text
    local function context_section(paths)
        local captured = child.lua(string.format(
            [[
            require('slopcode.ext.context').setup({ paths = %s })
            local captured
            return vim.async.run(function()
                require('slopcode.events').emit('before_turn', {
                    section = function(name, text)
                        captured = { name = name, text = text }
                    end,
                })
                return captured
            end):wait(10000)
        ]],
            vim.inspect(paths)
        ))
        return captured and captured.text
    end

    it('appends context file content to prompt', function()
        load_config()
        write_temp('/tmp/slopcode_test_context.txt', 'Important context here')
        local result = context_section({ '/tmp/slopcode_test_context.txt' })
        MiniTest.expect.no_equality(result:find('Important context here'), nil)
        MiniTest.expect.no_equality(result:find('<project_context>'), nil)
    end)

    it('puts exactly one section for the context file', function()
        load_config()
        write_temp('/tmp/slopcode_test_context.txt', 'Important context here')
        local result = context_section({ '/tmp/slopcode_test_context.txt' })
        local _, count = result:gsub('Important context here', '')
        MiniTest.expect.equality(count, 1)
    end)

    it('skips non-existent context files silently', function()
        load_config()
        local result = context_section({ '/tmp/slopcode_no_such_context_file.txt' })
        MiniTest.expect.equality(result, '')
    end)

    it('resolves bare filenames from cwd upward to root', function()
        load_config()
        local cwd = vim.fn.getcwd()
        write_temp(cwd .. '/TEST_CONTEXT.md', 'Test context from cwd')
        local result = context_section({ 'TEST_CONTEXT.md' })
        MiniTest.expect.no_equality(result:find('Test context from cwd'), nil)
        os.remove(cwd .. '/TEST_CONTEXT.md')
    end)

    it('deduplicates context files found at multiple directory levels', function()
        load_config()
        local cwd = vim.fn.getcwd()
        write_temp(cwd .. '/DEDUP_CTX.md', 'dedup content')
        local result = context_section({ 'DEDUP_CTX.md', 'DEDUP_CTX.md' })
        local _, count = result:gsub('dedup content', '')
        MiniTest.expect.equality(count, 1)
        os.remove(cwd .. '/DEDUP_CTX.md')
    end)

    it('includes section header with relative path', function()
        load_config()
        write_temp('/tmp/slopcode_test_section.txt', 'Section body')
        local result = context_section({ '/tmp/slopcode_test_section.txt' })
        MiniTest.expect.no_equality(result:find('<project_instructions'), nil)
    end)

    it('no Project Context section when no context files found', function()
        load_config()
        local result = context_section({})
        MiniTest.expect.equality(result, '')
    end)

    it('setup registers a before_turn handler that calls ctx.section("context", ...)', function()
        load_config()
        write_temp('/tmp/slopcode_test_context_setup.txt', 'ctx setup body')
        local captured = child.lua([[
            require('slopcode.ext.context').setup({ paths = { '/tmp/slopcode_test_context_setup.txt' } })
            local captured
            require('slopcode.events').emit('before_turn', {
                section = function(name, text)
                    captured = { name = name, text = text }
                end,
            })
            return captured
        ]])
        MiniTest.expect.equality(captured.name, 'context')
        MiniTest.expect.no_equality(captured.text:find('ctx setup body'), nil)
    end)

    it('a later setup({ paths = { B } }) applies and resets the cache', function()
        load_config()
        write_temp('/tmp/slopcode_test_context_a.txt', 'context A body')
        write_temp('/tmp/slopcode_test_context_b.txt', 'context B body')
        local info = child.lua([[
            local function capture()
                local captured
                return vim.async.run(function()
                    require('slopcode.events').emit('before_turn', {
                        section = function(name, text)
                            captured = { name = name, text = text }
                        end,
                    })
                    return captured
                end):wait(10000)
            end
            require('slopcode.ext.context').setup({ paths = { '/tmp/slopcode_test_context_a.txt' } })
            local first = capture()
            require('slopcode.ext.context').setup({ paths = { '/tmp/slopcode_test_context_b.txt' } })
            local second = capture()
            return { first = first.text, second = second.text }
        ]])
        MiniTest.expect.no_equality(info.first:find('context A body'), nil)
        MiniTest.expect.no_equality(info.second:find('context B body'), nil)
        MiniTest.expect.equality(info.second:find('context A body'), nil)
    end)
end)
