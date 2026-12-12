-- SPDX-License-Identifier: MIT

local models = require('slopcode.models')

--- Reader for Mistral `GET /v1/models`: `{ data = { { id, name?, max_context_length?, capabilities = { function_calling?, reasoning? } } } }`.
--- @async
--- @param endpoint table
--- @return table[]
return models.reader('/models', function(data)
    local list = type(data.data) == 'table' and data.data or data
    return models.collect(list, function(m)
        if type(m.id) ~= 'string' then
            return nil
        end
        local caps = type(m.capabilities) == 'table' and m.capabilities or {}
        if caps.function_calling == false then
            return nil
        end
        local model = { id = m.id, name = m.name or m.id }
        model.contextWindow = models.num_of(m.max_context_length)
        model.reasoning = models.bool_of(caps.reasoning)
        return model
    end)
end)
