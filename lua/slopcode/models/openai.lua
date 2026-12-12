-- SPDX-License-Identifier: MIT

local models = require('slopcode.models')

--- Reader for any OpenAI-compatible `/models` (OpenAI, Ollama, vLLM, llama.cpp, LM Studio, ...).
--- `{ data = { { id, name?, max_model_len?, meta = { n_ctx_train? } } } }` (`max_model_len` is vLLM, `meta.n_ctx_train` is llama.cpp).
--- @async
--- @param endpoint table
--- @return table[]
return models.reader('/models', function(data)
    return models.collect(data.data, function(m)
        if type(m.id) ~= 'string' then
            return nil
        end
        local meta = type(m.meta) == 'table' and m.meta or {}
        local model = { id = m.id, name = m.name or m.id }
        model.contextWindow = models.num_of(m.max_model_len, meta.n_ctx_train)
        return model
    end)
end)
