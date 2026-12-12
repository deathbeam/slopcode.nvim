-- SPDX-License-Identifier: MIT

local models = require('slopcode.models')

--- Reader for a LiteLLM proxy via `GET /model/info` (the only listing carrying limits/flags):
--- `{ data = { { model_name, model_info = { max_input_tokens, max_tokens, supports_function_calling, supports_reasoning } } } }`.
--- @async
--- @param endpoint table
--- @return table[]
return models.reader('/model/info', function(data)
    return models.collect(data.data, function(m)
        if type(m.model_name) ~= 'string' then
            return nil
        end
        local info = type(m.model_info) == 'table' and m.model_info or {}
        if info.supports_function_calling == false then
            return nil
        end
        local model = { id = m.model_name, name = m.model_name }
        model.contextWindow = models.num_of(info.max_input_tokens)
        model.maxTokens = models.num_of(info.max_output_tokens, info.max_tokens)
        model.reasoning = models.bool_of(info.supports_reasoning)
        return model
    end)
end)
