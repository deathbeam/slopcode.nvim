-- SPDX-License-Identifier: MIT

if vim.g.loaded_slopcode then
    return
end
vim.g.loaded_slopcode = 1

local parser = vim.api.nvim_get_runtime_file('parser/markdown.*', false)[1]
if parser then
    vim.treesitter.language.add('slopcode', { path = parser, symbol_name = 'markdown' })
end

for _, name in ipairs({ 'fs', 'vim', 'web', 'context', 'skills', 'compaction' }) do
    require('slopcode.ext.' .. name).setup()
end

vim.api.nvim_create_user_command('Slopcode', function(opts)
    local slop = require('slopcode')
    if opts.args and opts.args ~= '' then
        slop.open()
        slop.send(opts.args)
    else
        slop.toggle()
    end
end, { nargs = '?' })
