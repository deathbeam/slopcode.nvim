-- SPDX-License-Identifier: MIT

--- Event bus: handler registry, queue, debounce, subscriber notification.
local M = {}

local async = vim.async

--- @type table[]
local _queue = {}
--- @type vim.uv.Timer?
local _timer = nil
--- @type function[]
local _listeners = {}
--- @type table<string, function[]>
local _handlers = {}

--- Register a handler for an event type; repeats of the same fn are ignored.
--- @param type string
--- @param fn function
function M.on(type, fn)
    local handlers = _handlers[type]
    if not handlers then
        handlers = {}
        _handlers[type] = handlers
    end
    if not vim.list_contains(handlers, fn) then
        handlers[#handlers + 1] = fn
    end
end

--- Run handlers for an event type now, in registration order.
--- Handlers mutate `payload` in place; later handlers see earlier changes.
--- Runs in its own async task, so handlers may use the async fs/curl
--- helpers. Callers in a fast event must schedule onto the main loop first.
--- A throwing handler is reported as a status event and does not stop the rest.
--- @param type string
--- @param payload table
function M.emit(type, payload)
    if vim.in_fast_event() then
        error('events.emit: cannot run in a fast event, schedule it onto the main loop first', 0)
    end
    return async
        .run(function()
            for _, fn in ipairs(_handlers[type] or {}) do
                local ok, err = pcall(fn, payload)
                if not ok then
                    M.enqueue('status', { content = 'Event error (' .. type .. '): ' .. tostring(err) })
                end
            end
        end)
        :wait()
end

--- Queue an event for the next drain; schedules a drain if not pending.
--- @param type string
--- @param data table
function M.enqueue(type, data)
    data = data or {}
    data.type = type
    _queue[#_queue + 1] = data
    if not _timer then
        _timer = vim.defer_fn(function()
            M.drain()
        end, 16)
    end
end

--- Process all queued events and notify subscribers.
function M.drain()
    _timer = nil
    local batch = _queue
    _queue = {}
    if #batch == 0 then
        return
    end

    for i = #_listeners, 1, -1 do
        local listener = _listeners[i]
        if listener then
            listener(batch)
        end
    end
end

--- Subscribe a batch listener. Receives a table of events on each drain.
--- @param listener fun(events: table[])
--- @return function unsubscribe
function M.subscribe(listener)
    _listeners[#_listeners + 1] = listener
    return function()
        for i = 1, #_listeners do
            if _listeners[i] == listener then
                table.remove(_listeners, i)
                return
            end
        end
    end
end

return M
