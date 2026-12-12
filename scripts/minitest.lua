-- SPDX-License-Identifier: MIT

-- mini.test runner. Runtimepath and .deps setup lives in scripts/init.lua.

vim.opt.runtimepath:append(vim.fn.getcwd())
require('scripts/init')

local minitest = require('mini.test')
if _G.MiniTest == nil then
    minitest.setup()
end
minitest.run()
