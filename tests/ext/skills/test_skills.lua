-- SPDX-License-Identifier: MIT

--- Tests for slopcode.ext.skills extension

local child = MiniTest.new_child_neovim()

local skills_dir = vim.fn.tempname()
vim.fn.mkdir(skills_dir, 'p')
vim.fn.writefile({
    '---',
    'name: demo-skill',
    'description: Does demo things',
    '---',
    'Skill body',
}, skills_dir .. '/SKILL.md')

before_each(function()
    child.restart({ '-u', 'scripts/init.lua' })
end)

after_each(function()
    child.stop()
end)

describe('skills extension', function()
    it('setup registers a before_turn handler adding a skills section listing the skill', function()
        -- emit runs directly on the main thread (not in vim.async.run):
        -- regression test that events.emit runs handlers in a coroutine so
        -- the async fs helpers in utils/fs.lua work there.
        local captured = child.lua(string.format(
            [[
            require('slopcode.ext.skills').setup({ paths = { %s } })
            local captured
            require('slopcode.events').emit('before_turn', {
                section = function(name, text)
                    captured = { name = name, text = text }
                end,
            })
            return captured
        ]],
            vim.inspect(skills_dir)
        ))
        MiniTest.expect.equality(captured.name, 'skills')
        MiniTest.expect.no_equality(captured.text:find('<name>demo-skill</name>', 1, true), nil)
        MiniTest.expect.no_equality(captured.text:find('Does demo things', 1, true), nil)
    end)

    it('slash_completion with an empty query returns the skill item (emit from the main thread)', function()
        local items = child.lua(string.format(
            [[
            require('slopcode.ext.skills').setup({ paths = { %s } })
            local payload = { query = '', items = {} }
            require('slopcode.events').emit('slash_completion', payload)
            return payload.items
        ]],
            vim.inspect(skills_dir)
        ))
        MiniTest.expect.equality(items, {
            { word = '/demo-skill', abbr = 'demo-skill', info = 'Does demo things', kind = 'skill' },
        })
    end)

    it('slash_completion with a non-matching query returns no items', function()
        local items = child.lua(string.format(
            [[
            require('slopcode.ext.skills').setup({ paths = { %s } })
            local payload = { query = 'zzz-no-match', items = {} }
            require('slopcode.events').emit('slash_completion', payload)
            return payload.items
        ]],
            vim.inspect(skills_dir)
        ))
        MiniTest.expect.equality(items, {})
    end)

    it('setup() twice directly registers slash_completion once', function()
        local items = child.lua(string.format(
            [[
            require('slopcode.ext.skills').setup({ paths = { %s } })
            require('slopcode.ext.skills').setup()
            local payload = { query = '', items = {} }
            require('slopcode.events').emit('slash_completion', payload)
            return payload.items
        ]],
            vim.inspect(skills_dir)
        ))
        MiniTest.expect.equality(items, {
            { word = '/demo-skill', abbr = 'demo-skill', info = 'Does demo things', kind = 'skill' },
        })
    end)

    it('a later setup({ paths = { B } }) applies and resets the cache', function()
        local dir_b = vim.fn.tempname()
        vim.fn.mkdir(dir_b, 'p')
        vim.fn.writefile({
            '---',
            'name: other-skill',
            'description: Does other things',
            '---',
            'Other body',
        }, dir_b .. '/SKILL.md')
        local info = child.lua(string.format(
            [[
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
            require('slopcode.ext.skills').setup({ paths = { %s } })
            local first = capture()
            require('slopcode.ext.skills').setup({ paths = { %s } })
            local second = capture()
            return { first = first.text, second = second.text }
        ]],
            vim.inspect(skills_dir),
            vim.inspect(dir_b)
        ))
        MiniTest.expect.no_equality(info.first:find('<name>demo-skill</name>', 1, true), nil)
        MiniTest.expect.no_equality(info.second:find('<name>other-skill</name>', 1, true), nil)
        MiniTest.expect.equality(info.second:find('<name>demo-skill</name>', 1, true), nil)
    end)
end)
