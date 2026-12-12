-- SPDX-License-Identifier: MIT

local M = {}

function M.open(opts)
    require('slopcode.chat').open(opts)
end

function M.close()
    require('slopcode.chat').close()
end

function M.toggle(opts)
    require('slopcode.chat').toggle(opts)
end

function M.send(text)
    require('slopcode.chat').send(text)
end

function M.reset()
    require('slopcode.chat').reset()
end

function M.abort()
    require('slopcode.chat').abort()
end

function M.model()
    require('slopcode.chat').model()
end

return M
