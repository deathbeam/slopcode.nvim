-- SPDX-License-Identifier: MIT

local fs = require('slopcode.utils.fs')
local text = require('slopcode.utils.text')

--- @type string[]
local opts = { paths = { 'AGENTS.md', '~/.agents/AGENTS.md' } }

--- @type table?
local _cached = nil

--- @return {path: string, content: string}[]
local function build()
    if _cached then
        return _cached
    end

    local paths = opts.paths
    local cwd = vim.uv.cwd()

    local seen = {}
    for _, path in ipairs(paths) do
        seen[vim.fs.abspath(vim.fs.normalize(path))] = true
    end

    local sections = {}

    for path, _ in pairs(seen) do
        local stat = vim.uv.fs_stat(path)
        if stat and stat.type ~= 'directory' then
            local rel_path = vim.fs.relpath(cwd, path) or path
            local fd = fs.open(path, fs.O_RDONLY, tonumber('0644', 8))
            local fstat = fs.fstat(fd)
            local data = fs.read(fd, fstat.size, 0)
            fs.close(fd)

            sections[#sections + 1] = {
                path = rel_path,
                content = data,
            }
        end
    end

    _cached = sections
    return sections
end

--- @return string
local function section()
    local context_files = build()
    if #context_files == 0 then
        return ''
    end
    local lines = { '<project_context>' }
    for _, section in ipairs(context_files) do
        lines[#lines + 1] = ''
        lines[#lines + 1] = string.format('<project_instructions path="%s">', section.path)
        lines[#lines + 1] = text.xml_escape(section.content)
        lines[#lines + 1] = '</project_instructions>'
    end
    lines[#lines + 1] = ''
    lines[#lines + 1] = '</project_context>'
    return table.concat(lines, '\n')
end

local function before_turn(ctx)
    ctx.section('context', section())
end

return {
    setup = function(user_opts)
        opts = vim.tbl_extend('force', opts, user_opts or {})
        _cached = nil
        require('slopcode.events').on('before_turn', before_turn)
    end,
}
