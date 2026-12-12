-- SPDX-License-Identifier: MIT

local M = {}

local api = require('slopcode.api')

--- Collect mapper results (nil drops the entry) over a list.
--- @param list any
--- @param fn fun(m: table): table?
--- @return table[]
local function collect(list, fn)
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

--- List an endpoint's models via the litellm sidecar. Never throws: any
--- failure (bad endpoint, throwing header fn, sidecar error) returns {}.
--- Header functions are called with no arguments (discovery has no messages).
--- @async
--- @param endpoint table { url, provider?, api_key?, headers? }
--- @return table[]
function M.list(endpoint)
    local ok, models = pcall(function()
        if type(endpoint) ~= 'table' or type(endpoint.url) ~= 'string' or endpoint.url == '' then
            return {}
        end
        local headers = endpoint.headers
        if type(headers) == 'function' then
            headers = headers()
        end
        if type(headers) ~= 'table' then
            headers = {}
        end
        local provider = endpoint.provider
        if type(provider) ~= 'string' or provider == '' then
            provider = 'openai'
        end
        local r = api.models({
            provider = provider,
            api_base = endpoint.url:gsub('/+$', ''),
            api_key = endpoint.api_key,
            headers = vim.tbl_extend('force', {}, headers),
        })
        if type(r) ~= 'table' or r.error or type(r.models) ~= 'table' then
            return {}
        end
        return r.models
    end)
    if not ok or type(models) ~= 'table' then
        return {}
    end
    return models
end

--- Wrap a lister, mapping each model through `fn` (return nil to drop it).
--- @param base fun(endpoint: table): table[]
--- @param fn fun(model: table): table?
--- @return fun(endpoint: table): table[]
function M.map(base, fn)
    --- @async
    --- @param endpoint table
    --- @return table[]
    return function(endpoint)
        return collect(base(endpoint), fn)
    end
end

return M
