-- SPDX-License-Identifier: MIT

--- Shared test helpers (not a test script: mini.test only collects tests/**/test_*.lua).

local M = {}

--- Fake `litellm` package for the sidecar, via PYTHONPATH in the child.
--- Records every completion() call's kwargs to a temp file.
--- @param child table mini.test child Neovim
--- @return table fake with install/set_delay/records
function M.fake_litellm(child)
    local dir = vim.fn.tempname()
    local record_path = dir .. '/record.jsonl'
    local fixture = vim.fn.fnamemodify('tests/fixtures', ':p')
    return {
        install = function()
            vim.fn.mkdir(dir, 'p')
            vim.fn.delete(record_path)
            child.fn.setenv('PYTHONPATH', fixture)
            child.fn.setenv('SLOPECODE_FAKE_LITELLM_RECORD', record_path)
        end,
        set_delay = function(seconds)
            child.fn.setenv('SLOPECODE_FAKE_LITELLM_DELAY', tostring(seconds))
        end,
        records = function()
            local out = {}
            if vim.fn.filereadable(record_path) == 1 then
                for _, line in ipairs(vim.fn.readfile(record_path)) do
                    out[#out + 1] = vim.json.decode(line, { luanil = { object = true, array = true } })
                end
            end
            return out
        end,
    }
end
--- Tiny HTTP server on 127.0.0.1 for the sidecar's manual openai listing:
--- tests/fixtures/models_server.py (stdlib only), serving /api/v1/models etc.
--- @return table fake with start (returns port)/requests/stop
function M.fake_models_server()
    local dir = vim.fn.tempname()
    local port_path = dir .. '/port'
    local req_path = dir .. '/requests.jsonl'
    local script = vim.fn.fnamemodify('tests/fixtures/models_server.py', ':p')
    local job = nil
    return {
        start = function()
            vim.fn.mkdir(dir, 'p')
            vim.fn.delete(req_path)
            -- Not detached: jobstop must kill it (detached jobs survive stop()).
            job = vim.fn.jobstart({ 'python3', script, port_path, req_path })
            local ok = vim.wait(5000, function()
                return vim.fn.filereadable(port_path) == 1
            end, 50)
            if not ok then
                error('models server did not start')
            end
            return tonumber(vim.fn.readfile(port_path)[1])
        end,
        requests = function()
            local out = {}
            if vim.fn.filereadable(req_path) == 1 then
                for _, line in ipairs(vim.fn.readfile(req_path)) do
                    out[#out + 1] = vim.json.decode(line, { luanil = { object = true, array = true } })
                end
            end
            return out
        end,
        stop = function()
            if job then
                pcall(vim.fn.jobstop, job)
                job = nil
            end
        end,
    }
end

return M
