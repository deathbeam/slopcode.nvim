-- SPDX-License-Identifier: MIT

--- Tests for plugin/slopcode.lua startup registration

local child = MiniTest.new_child_neovim()

before_each(function()
    child.restart({ '-u', 'scripts/init.lua' })
end)

after_each(function()
    child.stop()
end)

describe('plugin/slopcode.lua', function()
    it('registers the default tools and context/skills hooks', function()
        MiniTest.expect.equality(child.lua_get('vim.g.loaded_slopcode == nil'), true)
        child.cmd('runtime plugin/slopcode.lua')
        local info = child.lua([[
            local names = {}
            for name in pairs(require('slopcode.config').tools) do
                names[#names + 1] = name
            end
            table.sort(names)
            local section_names = {}
            local messages = {}
            for i = 1, 10 do
                messages[i] = { role = 'user', content = string.rep('hello world ', 20) .. i }
            end
            require('slopcode.events').emit('before_turn', {
                messages = messages,
                model = { contextWindow = 128000 },
                section = function(name) section_names[#section_names + 1] = name end,
                push = function() end,
            })
            return { tools = names, sections = section_names }
        ]])
        MiniTest.expect.equality(info.tools, { 'bash', 'edit', 'fetch', 'find', 'grep', 'ls', 'read', 'vim', 'write' })
        MiniTest.expect.equality(info.sections, { 'context', 'skills' })
    end)
end)
