-- SPDX-License-Identifier: MIT

local M = {}

--- Keep the first N lines. Returns kept lines and a notice string if truncated.
--- @param lines string[]
--- @param max_lines integer
--- @param label? string  "lines", "entries", "matches"
--- @return string[] kept
--- @return string? notice
function M.head(lines, max_lines, label)
    label = label or 'lines'
    if #lines <= max_lines then
        return lines, nil
    end
    local kept = {}
    for i = 1, max_lines do
        kept[i] = lines[i]
    end
    return kept, string.format('... (%d more %s truncated)', #lines - max_lines, label)
end

--- Keep the last N lines. Returns kept lines and a notice string if truncated.
--- @param lines string[]
--- @param max_lines integer
--- @return string[] kept
--- @return string? notice
function M.tail(lines, max_lines)
    if #lines <= max_lines then
        return lines, nil
    end
    local kept = {}
    local start = #lines - max_lines + 1
    for i = start, #lines do
        kept[#kept + 1] = lines[i]
    end
    return kept, string.format('... (%d earlier lines truncated)', start - 1)
end

--- Truncate a single line to max_len chars, appending "..." if truncated.
--- @param line string
--- @param max_len integer
--- @return string
function M.line(line, max_len)
    if #line <= max_len then
        return line
    end
    return line:sub(1, max_len) .. '...'
end

--- Generate a UUID
---@return string
function M.uuid()
    local template = 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'
    return (
        string.gsub(template, '[xy]', function(c)
            local v = (c == 'x') and math.random(0, 0xf) or math.random(8, 0xb)
            return string.format('%x', v)
        end)
    )
end

--- Split content into lines, stripping the trailing empty line from a terminal \n.
--- @param content string
--- @return string[] lines
function M.to_lines(content)
    if content == '' then
        return {}
    end
    local lines = vim.split(content, '\n', { plain = true })
    if #lines > 0 and lines[#lines] == '' then
        lines[#lines] = nil
    end
    return lines
end

--- Escape special characters in a string for safe inclusion in XML.
--- @param s string
--- @return string
function M.xml_escape(s)
    s = string.gsub(s, '&', '&amp;')
    s = string.gsub(s, '<', '&lt;')
    s = string.gsub(s, '>', '&gt;')
    s = string.gsub(s, '"', '&quot;')
    s = string.gsub(s, "'", '&apos;')
    return s
end

-- Token estimation constants (based on Gemini CLI heuristic)
local ASCII_TOKENS_PER_CHAR = 0.25
local NON_ASCII_TOKENS_PER_CHAR = 1.3
local MAX_CHARS_FOR_FULL_HEURISTIC = 100000
local DEFAULT_CHARS_PER_TOKEN = 4

--- @param text string
--- @return integer
function M.estimate_tokens(text)
    if type(text) ~= 'string' then
        return 0
    end

    local len = #text
    if len > MAX_CHARS_FOR_FULL_HEURISTIC then
        return len / DEFAULT_CHARS_PER_TOKEN
    end

    local tokens = 0
    for i = 1, len do
        if text:byte(i) <= 127 then
            tokens = tokens + ASCII_TOKENS_PER_CHAR
        else
            tokens = tokens + NON_ASCII_TOKENS_PER_CHAR
        end
    end
    return tokens
end

--- @param messages table[]
--- @return integer
function M.estimate(messages)
    local total = 0
    for _, msg in ipairs(messages) do
        if type(msg.content) == 'string' then
            total = total + M.estimate_tokens(msg.content)
        end
        if msg.tool_calls and #msg.tool_calls > 0 then
            total = total + M.estimate_tokens(vim.json.encode(msg.tool_calls))
        end
        if msg.role == 'tool' and msg.tool_call_id then
            total = total + M.estimate_tokens(msg.tool_call_id)
        end
    end
    return math.floor(total)
end

return M
