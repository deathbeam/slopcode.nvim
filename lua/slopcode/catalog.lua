-- SPDX-License-Identifier: MIT

local M = {}

local _cache = {}

--- Resolve a reader row into a request-ready model table (new table; row is not mutated).
--- @param name string endpoint name
--- @param m table reader row
--- @param endpoint table
--- @return table
local function resolve(name, m, endpoint)
    local out = vim.tbl_extend('force', {}, m)
    local parser = endpoint.parser or require('slopcode.parsers.openai_completions')
    local base = (endpoint.url or ''):gsub('/+$', '')
    out.parser = parser
    out.key = name .. '/' .. m.id
    out.url = m.url or (base .. (type(parser) == 'table' and parser.suffix or ''))
    out.headers = m.headers or endpoint.headers
    out.name = m.name or m.id
    if out.contextWindow == nil then
        out.contextWindow = 128000
    end
    if out.maxTokens == nil then
        out.maxTokens = 8192
    end
    -- Unknown stays false: config.reasoning_effort defaults to 'medium' and api.lua
    -- would otherwise send reasoning params to models that never reported support.
    out.reasoning = (m.reasoning == true)
    out.temperature = (m.temperature ~= false)
    return out
end

--- Load (and cache) the resolved model list for one endpoint. Never throws.
--- @async
--- @param name string
--- @param endpoint table
--- @return table[]
local function load(name, endpoint)
    if _cache[name] then
        return _cache[name]
    end
    local ep = vim.tbl_extend('force', {}, endpoint)
    ep.url = (endpoint.url or ''):gsub('/+$', '')
    local reader = type(ep.models) == 'function' and ep.models or require('slopcode.models.openai')
    local ok, rows = pcall(reader, ep)
    if not ok or type(rows) ~= 'table' then
        rows = {}
    end
    local models = {}
    for _, m in ipairs(rows) do
        if type(m) == 'table' and type(m.id) == 'string' then
            models[#models + 1] = resolve(name, m, endpoint)
        end
    end
    table.sort(models, function(a, b)
        return a.key < b.key
    end)
    _cache[name] = models
    return models
end

--- Resolve `config.model` (`<endpoint>/<upstream model id>`). Never throws.
--- @async
--- @return table?, table?
function M.model()
    local config = require('slopcode.config')
    if type(config.model) ~= 'string' or type(config.endpoints) ~= 'table' then
        return nil, nil
    end
    local name, id = config.model:match('^([^/]+)/(.+)$')
    if not name then
        return nil, nil
    end
    local endpoint = config.endpoints[name]
    if type(endpoint) ~= 'table' or type(endpoint.url) ~= 'string' then
        return nil, nil
    end
    for _, m in ipairs(load(name, endpoint)) do
        if m.id == id then
            return m, m.parser
        end
    end
    local m = resolve(name, { id = id }, endpoint)
    return m, m.parser
end

--- List resolved models from every endpoint in `config.endpoints`, sorted by key.
--- @async
--- @return table[]
function M.build()
    local config = require('slopcode.config')
    local out = {}
    if type(config.endpoints) == 'table' then
        for name, endpoint in pairs(config.endpoints) do
            if
                type(name) == 'string'
                and not name:find('/', 1, true)
                and type(endpoint) == 'table'
                and type(endpoint.url) == 'string'
            then
                for _, m in ipairs(load(name, endpoint)) do
                    out[#out + 1] = m
                end
            end
        end
    end
    table.sort(out, function(a, b)
        return a.key < b.key
    end)
    return out
end

--- Clear the per-endpoint cache so the next load re-runs its reader.
function M.invalidate()
    _cache = {}
end

return M
