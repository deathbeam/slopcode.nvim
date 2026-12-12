-- SPDX-License-Identifier: MIT

--- Tests for slopcode.utils.text module

local child = MiniTest.new_child_neovim()

before_each(function()
    child.restart({ '-u', 'scripts/init.lua' })
end)

after_each(function()
    child.stop()
end)

describe('text.estimate', function()
    it('is positive and grows with longer content', function()
        local info = child.lua([[
            local text = require('slopcode.utils.text')
            local small = text.estimate({ { role = 'user', content = 'hello world' } })
            local large = text.estimate({ { role = 'user', content = string.rep('hello world ', 50) } })
            return { small = small, large = large }
        ]])
        MiniTest.expect.equality(info.small > 0, true)
        MiniTest.expect.equality(info.large > info.small, true)
    end)
end)
