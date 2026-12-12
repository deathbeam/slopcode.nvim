-- SPDX-License-Identifier: MIT

local models = require('slopcode.models')

--- Reader for the OpenCode Zen and Go model listings (`<base>/models`, bases `https://opencode.ai/zen/v1` and `https://opencode.ai/inference/go/v1`):
--- `data = { { id, name, capabilities, limit, status } }` or `models = { { ..., limits, ... } }`.
--- @async
--- @param endpoint table
--- @return table[]
return models.reader('/models', function(data)
    local list = type(data.models) == 'table' and data.models or data.data
    return models.collect(list, function(m)
        if type(m.id) ~= 'string' or m.status == 'deprecated' then
            return nil
        end
        local caps = type(m.capabilities) == 'table' and m.capabilities or {}
        if models.bool_of(caps.tools) == false then
            return nil
        end
        local limits = type(m.limit) == 'table' and m.limit or (type(m.limits) == 'table' and m.limits or {})
        local model = { id = m.id, name = m.name or m.id }
        model.contextWindow = models.num_of(limits.context)
        model.maxTokens = models.num_of(limits.output)
        model.reasoning = models.bool_of(caps.reasoning)
        return model
    end)
end)
