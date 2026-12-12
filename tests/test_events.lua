-- SPDX-License-Identifier: MIT

--- Tests for slopcode.events module

local child = MiniTest.new_child_neovim()

-----------------------------------------------------------------------
-- Helpers
-----------------------------------------------------------------------

local function load_modules()
    child.lua([[
        require('slopcode.events')
    ]])
end

-----------------------------------------------------------------------
-- Setup / Teardown
-----------------------------------------------------------------------

before_each(function()
    child.restart({ '-u', 'scripts/init.lua' })
end)

after_each(function()
    child.stop()
end)

-----------------------------------------------------------------------
-- Tests
-----------------------------------------------------------------------

describe('events.subscribe', function()
    it('receives events from drain', function()
        load_modules()
        child.lua([[
            _G._received = {}
            local unsub = require('slopcode.events').subscribe(function(events)
                _G._received = events
            end)
            require('slopcode.events').enqueue('user_message', { content = 'test' })
            require('slopcode.events').drain()
            _G._unsub = unsub
        ]])
        local count = child.lua_get('#_G._received')
        MiniTest.expect.equality(count, 1)
        local event_type = child.lua_get('_G._received[1].type')
        MiniTest.expect.equality(event_type, 'user_message')
    end)

    it('unsubscribe stops receiving events', function()
        load_modules()
        child.lua([[
            _G._received = {}
            local unsub = require('slopcode.events').subscribe(function(events)
                _G._received[#_G._received + 1] = events
            end)
            require('slopcode.events').enqueue('user_message', { content = 'first' })
            require('slopcode.events').drain()
            unsub()
            require('slopcode.events').enqueue('user_message', { content = 'second' })
            require('slopcode.events').drain()
        ]])
        local count = child.lua_get('#_G._received')
        MiniTest.expect.equality(count, 1)
    end)
end)

describe('events.batch', function()
    it('delivers all enqueued events in one batch', function()
        load_modules()
        child.lua([[
            _G._received = nil
            require('slopcode.events').subscribe(function(events)
                _G._received = events
            end)
            require('slopcode.events').enqueue('a', {})
            require('slopcode.events').enqueue('b', {})
            require('slopcode.events').enqueue('c', {})
            require('slopcode.events').drain()
        ]])
        local count = child.lua_get('#_G._received')
        MiniTest.expect.equality(count, 3)
    end)

    it('empty drain does not notify subscribers', function()
        load_modules()
        child.lua([[
            _G._called = false
            require('slopcode.events').subscribe(function()
                _G._called = true
            end)
            require('slopcode.events').drain()
        ]])
        local called = child.lua_get('_G._called')
        MiniTest.expect.equality(called, false)
    end)

    it('drain clears the queue', function()
        load_modules()
        child.lua([[
            _G._count = 0
            require('slopcode.events').subscribe(function(events)
                _G._count = _G._count + #events
            end)
            require('slopcode.events').enqueue('a', {})
            require('slopcode.events').drain()
            require('slopcode.events').drain()
        ]])
        local count = child.lua_get('_G._count')
        MiniTest.expect.equality(count, 1)
    end)
end)

describe('events.on/emit', function()
    it('runs handlers in order and later handlers see earlier mutations', function()
        load_modules()
        child.lua([[
            _G._order = {}
            local events = require('slopcode.events')
            events.on('before_turn', function(p) _G._order[#_G._order + 1] = 'a'; p.x = 1 end)
            events.on('before_turn', function(p) _G._order[#_G._order + 1] = 'b' .. tostring(p.x); p.x = 2 end)
            events.on('other', function(p) _G._order[#_G._order + 1] = 'other' end)
            _G._payload = {}
            events.emit('before_turn', _G._payload)
        ]])
        MiniTest.expect.equality(child.lua_get('_G._order'), { 'a', 'b1' })
        MiniTest.expect.equality(child.lua_get('_G._payload.x'), 2)
    end)

    it('a throwing handler enqueues a status event and later handlers still run', function()
        load_modules()
        child.lua([[
            _G._received = {}
            _G._ran = false
            local events = require('slopcode.events')
            events.subscribe(function(batch) _G._received = batch end)
            events.on('before_turn', function(p) error('boom') end)
            events.on('before_turn', function(p) _G._ran = true end)
            events.emit('before_turn', {})
            events.drain()
        ]])
        MiniTest.expect.equality(child.lua_get('_G._ran'), true)
        MiniTest.expect.equality(child.lua_get('_G._received[1].type'), 'status')
        MiniTest.expect.no_equality(
            child.lua_get('_G._received[1].content'):find('Event error %(before_turn%): .*boom'),
            nil
        )
    end)

    it('ignores repeats of the same fn for the same type', function()
        load_modules()
        child.lua([[
            _G._count = 0
            local events = require('slopcode.events')
            local fn = function(p) _G._count = _G._count + 1 end
            events.on('before_turn', fn)
            events.on('before_turn', fn)
            events.emit('before_turn', {})
        ]])
        MiniTest.expect.equality(child.lua_get('_G._count'), 1)
    end)

    it('emitting with no handlers is a no-op', function()
        load_modules()
        child.lua([[
            _G._payload = { x = 1 }
            require('slopcode.events').emit('before_turn', _G._payload)
        ]])
        MiniTest.expect.equality(child.lua_get('_G._payload.x'), 1)
    end)

    it('handler using vim.async.sleep works from a bare coroutine', function()
        load_modules()
        child.lua([[
            local events = require('slopcode.events')
            events.on('before_turn', function(p)
                vim.async.sleep(1)
                p.done = true
            end)
            _G._payload = {}
            _G._co = coroutine.create(function()
                events.emit('before_turn', _G._payload)
            end)
            _G._resume_ok = coroutine.resume(_G._co)
        ]])
        MiniTest.expect.equality(child.lua_get('_G._resume_ok'), true)
        MiniTest.expect.equality(child.lua_get('_G._payload.done'), true)
        MiniTest.expect.equality(child.lua_get('coroutine.status(_G._co)'), 'dead')
    end)

    it('emit inside a vim.async.run task where the handler itself waits on a nested task completes', function()
        load_modules()
        child.lua([[
            local events = require('slopcode.events')
            events.on('before_turn', function(p)
                vim.async.run(function() p.inner = true end):wait(10000)
                p.done = true
            end)
            _G._payload = {}
            vim.async.run(function()
                events.emit('before_turn', _G._payload)
                _G._outer_done = true
            end):wait(10000)
        ]])
        MiniTest.expect.equality(child.lua_get('_G._payload.inner'), true)
        MiniTest.expect.equality(child.lua_get('_G._payload.done'), true)
        MiniTest.expect.equality(child.lua_get('_G._outer_done'), true)
    end)

    it('emit from a libuv timer callback (fast event) raises a clear error', function()
        load_modules()
        child.lua([[
            local events = require('slopcode.events')
            _G._emit_ok = nil
            local timer = vim.uv.new_timer()
            timer:start(1, 0, function()
                _G._emit_ok, _G._emit_err = pcall(function()
                    events.emit('before_turn', {})
                end)
                timer:close()
            end)
            vim.wait(5000, function() return _G._emit_ok ~= nil end)
        ]])
        MiniTest.expect.equality(child.lua_get('_G._emit_ok'), false)
        MiniTest.expect.no_equality(child.lua_get('_G._emit_err'):find('cannot run in a fast event', 1, true), nil)
    end)
end)
