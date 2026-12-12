-- SPDX-License-Identifier: MIT

local M = {}

local config = require('slopcode.config')

--- @param text string
--- @return string
local function expand(text)
    local cwd = vim.uv.cwd()
    local prompt_snippets = {}
    local prompt_guidelines = {}
    for tool_name, tool in pairs(config.tools or {}) do
        if tool.promptSnippet then
            prompt_snippets[#prompt_snippets + 1] = string.format('- %s: %s', tool_name, tool.promptSnippet)
        end
        if tool.promptGuidelines then
            for _, guideline in ipairs(tool.promptGuidelines) do
                prompt_guidelines[#prompt_guidelines + 1] = string.format('- %s', guideline)
            end
        end
    end
    text = text:gsub('%${PROMPT_SNIPPETS}', function()
        return table.concat(prompt_snippets, '\n')
    end)
    text = text:gsub('%${PROMPT_GUIDELINES}', function()
        return table.concat(prompt_guidelines, '\n')
    end)
    text = text:gsub('%${CWD}', function()
        return cwd
    end)
    text = text:gsub('%${DATE}', function()
        return os.date('%Y-%m-%d')
    end)
    text = text:gsub('%${VIMRUNTIME}', function()
        return os.getenv('VIMRUNTIME') or ''
    end)
    local dir = require('slopcode.sessions').dir()
    text = text:gsub('%${SESSIONS_DIR}', function()
        return dir
    end)
    return text
end

--- @param sections { name: string, text: string }[]
--- @return string
function M.build(sections)
    if not sections or #sections == 0 then
        return ''
    end
    local texts = {}
    for i, section in ipairs(sections) do
        local text = section.text or ''
        if section.name == 'base' then
            text = expand(text)
        end
        texts[i] = text
    end
    return vim.trim(table.concat(texts, '\n\n')) .. '\n'
end

return M
