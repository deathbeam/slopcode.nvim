-- SPDX-License-Identifier: MIT

local M = {}

--- Return a header function that builds a bearer Authorization header from an env var.
--- @param env string
--- @return fun(messages?: table[]): table<string, string>
function M.bearer(env)
    return function()
        return { Authorization = 'Bearer ' .. (os.getenv(env) or '') }
    end
end

--- Merge header tables and/or header functions left to right; later keys override earlier.
--- Each function is dot-called with `messages`; nil and non-table parts/results are skipped.
--- @vararg table<string, string>|fun(messages?: table[]): table<string, string>?
--- @return fun(messages?: table[]): table<string, string>
function M.merge(...)
    local n = select('#', ...)
    local parts = { ... }
    --- @param messages? table[]
    --- @return table<string, string>
    return function(messages)
        local out = {}
        for i = 1, n do
            local part = parts[i]
            local t = type(part) == 'function' and part(messages) or part
            if type(t) == 'table' then
                out = vim.tbl_extend('force', out, t)
            end
        end
        return out
    end
end

return M
