-- SPDX-License-Identifier: MIT

local M = {}

local curl = require('slopcode.utils.curl')

--- Boolean from a bool or a `{ supported = bool }` table, else nil.
--- @param v any
--- @return boolean?
function M.bool_of(v)
    if type(v) == 'boolean' then
        return v
    end
    if type(v) == 'table' and type(v.supported) == 'boolean' then
        return v.supported
    end
    return nil
end

--- First numeric value among the arguments, else nil.
--- @param ... any
--- @return number?
function M.num_of(...)
    for i = 1, select('#', ...) do
        local v = select(i, ...)
        if type(v) == 'number' then
            return v
        end
    end
    return nil
end

--- Collect mapper results (nil drops the entry) over a list.
--- @param list any
--- @param fn fun(m: table): table?
--- @return table[]
function M.collect(list, fn)
    local out = {}
    if type(list) ~= 'table' then
        return out
    end
    for _, m in ipairs(list) do
        if type(m) == 'table' then
            local model = fn(m)
            if type(model) == 'table' then
                out[#out + 1] = model
            end
        end
    end
    return out
end

--- Build a reader for `path` on the endpoint; it fetches via curl and never throws.
--- Header functions are called with no arguments (discovery has no messages).
--- @param path string
--- @param map fun(data: table): table[]
--- @return fun(endpoint: table): table[]
function M.reader(path, map)
    --- @async
    --- @param endpoint table
    --- @return table[]
    return function(endpoint)
        local ok, models = pcall(function()
            if type(endpoint) ~= 'table' or type(endpoint.url) ~= 'string' then
                return {}
            end
            local headers = endpoint.headers
            if type(headers) == 'function' then
                headers = headers()
            end
            if type(headers) ~= 'table' then
                headers = nil
            end
            local url = endpoint.url:gsub('/+$', '') .. path
            local data, err = curl.get(url, { json = true, headers = headers, max_time = 30 })
            if err or type(data) ~= 'table' then
                return {}
            end
            return map(data)
        end)
        if not ok or type(models) ~= 'table' then
            return {}
        end
        return models
    end
end

--- Wrap a reader, mapping each model through `fn` (return nil to drop it).
--- @param base fun(endpoint: table): table[]
--- @param fn fun(model: table): table?
--- @return fun(endpoint: table): table[]
function M.map(base, fn)
    --- @async
    --- @param endpoint table
    --- @return table[]
    return function(endpoint)
        return M.collect(base(endpoint), fn)
    end
end

return M
