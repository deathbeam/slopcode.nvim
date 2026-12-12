-- SPDX-License-Identifier: MIT

local models = require('slopcode.models')

--- Reader for OpenRouter `GET /models`: `{ data = { { id, name, context_length, architecture = { input_modalities }, top_provider = { max_completion_tokens }, supported_parameters, status } } }`.
--- @async
--- @param endpoint table
--- @return table[]
return models.reader('/models', function(data)
    return models.collect(data.data, function(m)
        if type(m.id) ~= 'string' or m.status == 'deprecated' then
            return nil
        end
        local params = m.supported_parameters
        if type(params) == 'table' and not vim.list_contains(params, 'tools') then
            return nil
        end
        local top_provider = type(m.top_provider) == 'table' and m.top_provider or {}
        local arch = type(m.architecture) == 'table' and m.architecture or {}
        local model = { id = m.id, name = m.name or m.id }
        model.contextWindow = models.num_of(m.context_length)
        model.maxTokens = models.num_of(top_provider.max_completion_tokens)
        if type(arch.input_modalities) == 'table' and #arch.input_modalities > 0 then
            model.input = arch.input_modalities
        end
        if type(params) == 'table' then
            model.reasoning = vim.list_contains(params, 'reasoning')
            model.temperature = vim.list_contains(params, 'temperature')
        end
        return model
    end)
end)
