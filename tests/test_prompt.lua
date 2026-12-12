-- SPDX-License-Identifier: MIT

--- Tests for slopcode.prompt module
---
--- Tests prompt.build(sections) composition and context file resolution.
--- Uses child Neovim because prompt.lua calls vim.fn and vim.api.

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
-- Tests: prompt.build(sections)
-----------------------------------------------------------------------

describe('prompt.build', function()
    it('returns empty string for empty sections', function()
        load_config()
        local result = child.lua("return require('slopcode.prompt').build({})")
        MiniTest.expect.equality(result, '')
    end)

    it('joins sections with a blank line and a trailing newline, expanding only base', function()
        load_config()
        local result = child.lua([[
            return require('slopcode.prompt').build({
                { name = 'a', text = 'A' },
                { name = 'b', text = 'B ${CWD}' },
            })
        ]])
        MiniTest.expect.equality(result, 'A\n\nB ${CWD}\n')
    end)

    it('expands placeholders in the base section', function()
        load_config()
        local result = child.lua([[
            local config = require('slopcode.config')
            config.tools = {
                fake = {
                    promptSnippet = 'Do a fake thing',
                    promptGuidelines = { 'Use fake wisely' },
                },
            }
            return require('slopcode.prompt').build({ {
                name = 'base',
                text = '${PROMPT_SNIPPETS}\n${PROMPT_GUIDELINES}\n${CWD}\n${DATE}\n${SESSIONS_DIR}',
            } })
        ]])
        MiniTest.expect.no_equality(result:find('- fake: Do a fake thing', 1, true), nil)
        MiniTest.expect.no_equality(result:find('- Use fake wisely', 1, true), nil)
        local cwd = child.lua_get('vim.fn.getcwd()')
        MiniTest.expect.no_equality(result:find(cwd, 1, true), nil)
        MiniTest.expect.no_equality(result:match('%d%d%d%d%-%d%d%-%d%d'), nil)
        MiniTest.expect.no_equality(result:find('slopcode/sessions', 1, true), nil)
        MiniTest.expect.equality(result:find('${'), nil)
    end)

    it('leaves no template variables in the default system prompt', function()
        load_config()
        local result = child.lua([[
            local config = require('slopcode.config')
            return require('slopcode.prompt').build({ { name = 'base', text = config.system_prompt } })
        ]])
        MiniTest.expect.equality(result:find('${CWD}'), nil)
        MiniTest.expect.equality(result:find('${DATE}'), nil)
        MiniTest.expect.equality(result:find('${PROMPT_SNIPPETS}'), nil)
        MiniTest.expect.equality(result:find('${PROMPT_GUIDELINES}'), nil)
        MiniTest.expect.equality(result:find('${VIMRUNTIME}'), nil)
        MiniTest.expect.equality(result:find('${SESSIONS_DIR}'), nil)
    end)
end)
