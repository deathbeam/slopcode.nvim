-- SPDX-License-Identifier: MIT

local tools = { 'read', 'write', 'edit', 'grep', 'ls', 'find' }

return {
    setup = function()
        local config = require('slopcode.config')
        for _, name in ipairs(tools) do
            config.tools[name] = require('slopcode.ext.fs.tools.' .. name)
        end
    end,
}
