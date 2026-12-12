-- SPDX-License-Identifier: MIT

--- Tests for slopcode.agent module

local child = MiniTest.new_child_neovim()

local tmp_state

-- Stub api/catalog in the child before slopcode.agent is first required
-- there (agent.lua takes both via top-level requires), and capture events.
local STUB = [[
    _G.__calls = {}
    _G.__events = {}
    package.loaded['slopcode.api'] = {
        stream = function(messages, tools, opts)
            _G.__calls[#_G.__calls + 1] = { messages = messages, tools = tools }
            _G.__system = messages[1] and messages[1].content or nil
            if _G.__queue and #_G.__queue > 0 then
                return table.remove(_G.__queue, 1)
            end
            return { content = 'ok', finish_reason = 'stop' }
        end,
        complete = function(messages, opts)
            return { content = 'summary' }
        end,
    }
    package.loaded['slopcode.catalog'] = {
        model = function()
            return {
                id = 'm',
                litellm_model = 'openai/m',
                api_base = 'http://x/v1',
                contextWindow = _G.__ctx_window or 128000,
                maxTokens = 8192,
            }
        end,
    }
    require('slopcode.events').subscribe(function(events)
        for _, e in ipairs(events) do
            _G.__events[#_G.__events + 1] = e
        end
    end)
]]

local function run_turn(text)
    child.lua(string.format("vim.async.run(require('slopcode.agent').run, %s):wait(10000)", vim.inspect(text or 'hi')))
    child.lua("require('slopcode.events').drain()")
end

local function get_events()
    return child.lua([[
        local out = {}
        for _, e in ipairs(_G.__events) do
            out[#out + 1] = { type = e.type, content = e.content, session_id = e.session_id }
        end
        return out
    ]]) or {}
end

local function find_event(events, pred)
    for i, e in ipairs(events) do
        if pred(e) then
            return i, e
        end
    end
    return nil, nil
end

-----------------------------------------------------------------------
-- Setup / Teardown
-----------------------------------------------------------------------

before_each(function()
    tmp_state = vim.fn.tempname()
    vim.env.XDG_STATE_HOME = tmp_state
    child.restart({ '-u', 'scripts/init.lua' })
    child.lua(STUB)
end)

after_each(function()
    child.stop()
    vim.env.XDG_STATE_HOME = nil
    if tmp_state then
        vim.fn.delete(tmp_state, 'rf')
        tmp_state = nil
    end
end)

-----------------------------------------------------------------------
-- Tests
-----------------------------------------------------------------------

describe('agent module', function()
    it('messages table is initially empty', function()
        child.lua('require("slopcode.agent")')
        local count = child.lua_get('#require("slopcode.agent").messages()')
        MiniTest.expect.equality(count, 0)
    end)

    it('running returns false initially', function()
        child.lua('require("slopcode.agent")')
        local running = child.lua_get('require("slopcode.agent").running()')
        MiniTest.expect.equality(running, false)
    end)

    it('push adds to queue and drain returns it', function()
        child.lua('require("slopcode.agent")')
        child.lua('require("slopcode.agent").push("test message")')
        local msgs = child.lua_get('require("slopcode.agent").drain()')
        MiniTest.expect.equality(type(msgs), 'table')
        MiniTest.expect.equality(#msgs, 1)
        MiniTest.expect.equality(msgs[1], 'test message')
    end)

    it('drain clears the queue', function()
        child.lua('require("slopcode.agent")')
        child.lua('require("slopcode.agent").push("msg1")')
        child.lua('require("slopcode.agent").drain()')
        local msgs = child.lua_get('require("slopcode.agent").drain()')
        MiniTest.expect.equality(#msgs, 0)
    end)

    it('reset clears messages in-place', function()
        child.lua([[
            require("slopcode.agent")
            local agent = require("slopcode.agent")
            table.insert(agent.messages(), { role = "user", content = "hello" })
        ]])
        local count_before = child.lua_get('#require("slopcode.agent").messages()')
        MiniTest.expect.equality(count_before, 1)

        child.lua('require("slopcode.agent").reset()')
        local count_after = child.lua_get('#require("slopcode.agent").messages()')
        MiniTest.expect.equality(count_after, 0)
    end)

    it('stores thinking_blocks on the tool-call message, replays and saves them', function()
        child.lua([[
            _G.__queue = {
                {
                    content = '',
                    reasoning = 'thinking ',
                    thinking_blocks = { { type = 'thinking', thinking = 'thinking ', signature = 'sig-fake' } },
                    tool_calls = { { id = 'call_1', type = 'function', ['function'] = { name = 'nope', arguments = '{}' } } },
                    finish_reason = 'tool_calls',
                },
                { content = 'done', finish_reason = 'stop' },
            }
            require('slopcode.agent')
        ]])
        run_turn('hi')
        -- second api call: [system, user, assistant (tool call), tool]
        local replayed = child.lua_get('_G.__calls[2].messages[3].thinking_blocks')
        MiniTest.expect.equality(#replayed, 1)
        MiniTest.expect.equality(replayed[1].type, 'thinking')
        MiniTest.expect.equality(replayed[1].thinking, 'thinking ')
        MiniTest.expect.equality(replayed[1].signature, 'sig-fake')
        local stored = child.lua_get("require('slopcode.agent').messages()[2].thinking_blocks")
        MiniTest.expect.equality(stored[1].signature, 'sig-fake')
        local saved = child.lua([[
            local dir = require('slopcode.sessions').dir()
            local files = vim.fn.readdir(dir)
            return table.concat(vim.fn.readfile(dir .. '/' .. files[1]), '\n')
        ]])
        MiniTest.expect.no_equality(saved:find('sig-fake', 1, true), nil)
        MiniTest.expect.no_equality(saved:find('<thinking_blocks>', 1, true), nil)
    end)
end)

-----------------------------------------------------------------------
-- Tests: before_turn hooks
-----------------------------------------------------------------------

describe('agent before_turn hooks', function()
    it('hook receives ctx with base section, messages, model, push', function()
        child.lua([[
            require('slopcode.events').on('before_turn', function(ctx)
                _G.__ctx = {
                    section_name = ctx.sections[1].name,
                    n_msgs = #ctx.messages,
                    first = ctx.messages[1].content,
                    model_id = ctx.model.id,
                    has_push = type(ctx.push) == 'function',
                    has_session = type(ctx.session_id) == 'string',
                }
            end)
        ]])
        run_turn('hi')
        local seen = child.lua_get('_G.__ctx')
        MiniTest.expect.equality(seen.section_name, 'base')
        MiniTest.expect.equality(seen.n_msgs, 1)
        MiniTest.expect.equality(seen.first, 'hi')
        MiniTest.expect.equality(seen.model_id, 'm')
        MiniTest.expect.equality(seen.has_push, true)
        MiniTest.expect.equality(seen.has_session, true)
        MiniTest.expect.equality(child.lua_get('_G.__calls[1].tools[1].type'), 'function')
        MiniTest.expect.equality(child.lua_get("_G.__calls[1].tools[1]['function'].name"), 'bash')
    end)

    it('ctx.section appends, replaces in place, removes, and no-ops on absent', function()
        child.lua([[
            require('slopcode.events').on('before_turn', function(ctx)
                ctx.section('x', 'hi')
                _G.__append = { n = #ctx.sections, name = ctx.sections[2].name, text = ctx.sections[2].text }
                ctx.section('x', 'bye')
                _G.__replace = { n = #ctx.sections, name = ctx.sections[2].name, text = ctx.sections[2].text }
                ctx.section('x', '')
                _G.__remove = { n = #ctx.sections }
                ctx.section('nope', '')
                _G.__noop = { n = #ctx.sections }
            end)
        ]])
        run_turn('hi')
        local append = child.lua_get('_G.__append')
        MiniTest.expect.equality(append.n, 2)
        MiniTest.expect.equality(append.name, 'x')
        MiniTest.expect.equality(append.text, 'hi')
        local replace = child.lua_get('_G.__replace')
        MiniTest.expect.equality(replace.n, 2)
        MiniTest.expect.equality(replace.name, 'x')
        MiniTest.expect.equality(replace.text, 'bye')
        MiniTest.expect.equality(child.lua_get('_G.__remove.n'), 1)
        MiniTest.expect.equality(child.lua_get('_G.__noop.n'), 1)
    end)

    it('a throwing hook yields a status event and the turn completes', function()
        child.lua([[
            local events = require('slopcode.events')
            events.on('before_turn', function(ctx) error('boom') end)
            events.on('before_turn', function(ctx) _G.__second = true end)
        ]])
        run_turn('hi')
        local _, ev = find_event(get_events(), function(e)
            return e.type == 'status' and e.content and e.content:match('Event error %(before_turn%)')
        end)
        MiniTest.expect.no_equality(ev, nil)
        MiniTest.expect.equality(child.lua_get('_G.__second'), true)
        MiniTest.expect.no_equality(child.lua_get('_G.__system'), nil)
        MiniTest.expect.equality(child.lua_get('#_G.__calls'), 1)
    end)

    local function bad_messages_case(bad)
        child.lua(string.format(
            [=[
            _G.__bad = true
            require('slopcode.events').on('before_turn', function(ctx)
                _G.__sid = ctx.session_id
                if _G.__bad then ctx.messages = %s end
            end)
        ]=],
            bad
        ))
        run_turn('hi')
        local _, ev = find_event(get_events(), function(e)
            return e.type == 'status' and e.content == 'Hook error (before_turn): messages must be a table'
        end)
        MiniTest.expect.no_equality(ev, nil)
        MiniTest.expect.equality(child.lua_get('#require("slopcode.agent").messages()'), 2)
        MiniTest.expect.equality(child.lua_get('#_G.__calls'), 1)
        local sid = child.lua_get('_G.__sid')
        child.lua('_G.__bad = false')
        run_turn('again')
        MiniTest.expect.equality(child.lua_get('#require("slopcode.agent").messages()'), 4)
        MiniTest.expect.equality(child.lua_get('#_G.__calls'), 2)
        MiniTest.expect.equality(child.lua_get('_G.__sid'), sid)
    end

    it('hook assigning nil to ctx.messages is rejected and a later turn succeeds', function()
        bad_messages_case('nil')
    end)

    it('hook assigning a string to ctx.messages is rejected and a later turn succeeds', function()
        bad_messages_case("'oops'")
    end)

    it('a later hook sees replaced messages; run clears, replays and rotates session', function()
        child.lua([[
            local events = require('slopcode.events')
            events.on('before_turn', function(ctx) ctx.messages = { { role = 'user', content = 'new' } } end)
            events.on('before_turn', function(ctx)
                _G.__seen = { n = #ctx.messages, first = ctx.messages[1].content }
            end)
        ]])
        run_turn('hi')
        local seen = child.lua_get('_G.__seen')
        MiniTest.expect.equality(seen.n, 1)
        MiniTest.expect.equality(seen.first, 'new')

        local events = get_events()
        local clear_i = find_event(events, function(e)
            return e.type == 'clear'
        end)
        MiniTest.expect.no_equality(clear_i, nil)
        local replay_i, replay = find_event(events, function(e)
            return e.type == 'user_message' and e.content == 'new'
        end)
        MiniTest.expect.no_equality(replay, nil)
        MiniTest.expect.equality(clear_i < replay_i, true)
        MiniTest.expect.equality(child.lua_get('_G.__calls[1].messages[2].content'), 'new')

        local info = child.lua([[
            local start_id
            for _, e in ipairs(_G.__events) do
                if e.type == 'agent_start' then start_id = e.session_id end
            end
            return {
                start_id = start_id,
                files = vim.fn.readdir(require('slopcode.sessions').dir()),
            }
        ]])
        MiniTest.expect.no_equality(info.start_id, nil)
        MiniTest.expect.equality(#info.files, 1)
        MiniTest.expect.no_equality(info.files[1], info.start_id .. '.xml')
    end)

    it('hooks run before queued messages are injected', function()
        child.lua([[
            local agent = require('slopcode.agent')
            agent.push('late')
            require('slopcode.events').on('before_turn', function(ctx)
                _G.__hook_contents = {}
                for _, m in ipairs(ctx.messages) do
                    _G.__hook_contents[#_G.__hook_contents + 1] = m.content
                end
            end)
        ]])
        run_turn('hi')
        MiniTest.expect.equality(child.lua_get('_G.__hook_contents'), { 'hi' })
        local sent = child.lua([[
            local out = {}
            for _, m in ipairs(_G.__calls[1].messages) do
                out[#out + 1] = m.content
            end
            return out
        ]])
        -- sent[1] is the system message; the queued 'late' is injected after the hooks
        MiniTest.expect.equality(sent[2], 'hi')
        MiniTest.expect.equality(sent[3], 'late')
    end)

    it('system message equals prompt.build of the base section by default', function()
        run_turn('hi')
        local expected = child.lua([[
            local config = require('slopcode.config')
            return require('slopcode.prompt').build({ { name = 'base', text = config.system_prompt } })
        ]])
        MiniTest.expect.equality(child.lua_get('_G.__system'), expected)
    end)

    it('system message equals prompt.build(ctx.sections) after a hook adds a section', function()
        child.lua([[
            require('slopcode.events').on('before_turn', function(ctx)
                ctx.section('extra', 'EXTRA ${CWD}')
                _G.__sections = vim.deepcopy(ctx.sections)
            end)
        ]])
        run_turn('hi')
        local expected = child.lua("return require('slopcode.prompt').build(_G.__sections)")
        local system = child.lua_get('_G.__system')
        MiniTest.expect.equality(system, expected)
        MiniTest.expect.no_equality(system:find('EXTRA ${CWD}', 1, true), nil)
    end)

    it('system message is empty when a hook removes base', function()
        child.lua([[
            require('slopcode.events').on('before_turn', function(ctx) ctx.section('base', '') end)
        ]])
        run_turn('hi')
        MiniTest.expect.equality(child.lua_get('_G.__system'), '')
    end)
end)

-----------------------------------------------------------------------
-- Tests: setup() wiring
-----------------------------------------------------------------------

describe('setup wiring', function()
    it('without setup, tools are bash only and emitting before_turn is a no-op', function()
        local info = child.lua([[
            local config = require('slopcode.config')
            local names = {}
            for name in pairs(config.tools) do names[#names + 1] = name end
            table.sort(names)
            local ran = false
            local ctx = { messages = {}, section = function() ran = true end }
            require('slopcode.events').emit('before_turn', ctx)
            return { tools = names, ran = ran, n_messages = #ctx.messages }
        ]])
        MiniTest.expect.equality(info.tools, { 'bash' })
        MiniTest.expect.equality(info.ran, false)
        MiniTest.expect.equality(info.n_messages, 0)
    end)

    it('setup() registers default tools and context, skills, compaction hooks in order', function()
        child.lua([[
            require('slopcode.ext.fs').setup()
            require('slopcode.ext.vim').setup()
            require('slopcode.ext.web').setup()
            require('slopcode.ext.context').setup({ paths = {} })
            require('slopcode.ext.skills').setup({ paths = {} })
            require('slopcode.ext.compaction').setup()
        ]])
        local info = child.lua([[
            local config = require('slopcode.config')
            local names = {}
            for name in pairs(config.tools) do
                names[#names + 1] = name
            end
            table.sort(names)
            -- Emit before_turn on one fake ctx: context and skills record their
            -- sections (in order), then compaction pushes its two statuses.
            local section_names = {}
            local statuses = {}
            local messages = {}
            for i = 1, 10 do
                messages[i] = { role = 'user', content = string.rep('hello world ', 20) .. i }
            end
            local ctx = {
                messages = messages,
                model = { contextWindow = 100 },
                section = function(name, text) section_names[#section_names + 1] = name end,
                push = function(_, e) statuses[#statuses + 1] = e.content end,
            }
            require('slopcode.events').emit('before_turn', ctx)
            return {
                tools = names,
                sections = section_names,
                statuses = statuses,
            }
        ]])
        MiniTest.expect.equality(info.tools, { 'bash', 'edit', 'fetch', 'find', 'grep', 'ls', 'read', 'vim', 'write' })
        MiniTest.expect.equality(info.sections, { 'context', 'skills' })
        MiniTest.expect.equality(info.statuses, { 'Compacting context...', 'Context compacted' })
    end)

    it('setup() twice does not duplicate hooks', function()
        local info = child.lua([[
            require('slopcode.ext.context').setup({ paths = {} })
            require('slopcode.ext.skills').setup({ paths = {} })
            require('slopcode.ext.compaction').setup()
            require('slopcode.ext.context').setup()
            require('slopcode.ext.skills').setup()
            require('slopcode.ext.compaction').setup()
            local section_names = {}
            local statuses = {}
            local messages = {}
            for i = 1, 10 do
                messages[i] = { role = 'user', content = string.rep('hello world ', 20) .. i }
            end
            require('slopcode.events').emit('before_turn', {
                messages = messages,
                model = { contextWindow = 100 },
                section = function(name) section_names[#section_names + 1] = name end,
                push = function(_, e) statuses[#statuses + 1] = e.content end,
            })
            return { sections = section_names, statuses = statuses }
        ]])
        MiniTest.expect.equality(info.sections, { 'context', 'skills' })
        MiniTest.expect.equality(info.statuses, { 'Compacting context...', 'Context compacted' })
    end)

    it('a later compaction setup({ threshold = 0.99 }) applies', function()
        -- probe(): emit before_turn on an 800-token fixture (8 x 400 chars)
        -- at a 1500-token window: compaction at 0.5; a later 0.99 setup applies.
        local info = child.lua([[
            local function probe()
                local messages = {}
                for i = 1, 8 do
                    messages[i] = { role = 'user', content = string.rep('a', 400) }
                end
                local pushed = {}
                require('slopcode.events').emit('before_turn', {
                    messages = messages,
                    model = { contextWindow = 1500 },
                    section = function() end,
                    push = function(_, e) pushed[#pushed + 1] = e.content end,
                })
                return #pushed
            end
            require('slopcode.ext.context').setup({ paths = {} })
            require('slopcode.ext.skills').setup({ paths = {} })
            require('slopcode.ext.compaction').setup({ threshold = 0.5 })
            local before = probe()
            require('slopcode.ext.compaction').setup({ threshold = 0.99 })
            local after = probe()
            return { before = before, after = after }
        ]])
        MiniTest.expect.equality(info.before, 2)
        MiniTest.expect.equality(info.after, 0)
    end)

    it('a repeat setup() with no options keeps the previously set threshold', function()
        local info = child.lua([[
            require('slopcode.ext.compaction').setup({ threshold = 0.5 })
            require('slopcode.ext.context').setup({ paths = {} })
            require('slopcode.ext.skills').setup({ paths = {} })
            require('slopcode.ext.compaction').setup()
            local messages = {}
            for i = 1, 8 do
                messages[i] = { role = 'user', content = string.rep('a', 400) }
            end
            local pushed = {}
            require('slopcode.events').emit('before_turn', {
                messages = messages,
                model = { contextWindow = 1500 },
                section = function() end,
                push = function(_, e) pushed[#pushed + 1] = e.content end,
            })
            return { n_pushed = #pushed }
        ]])
        MiniTest.expect.equality(info.n_pushed, 2)
    end)

    it('setup() with context and skills puts their sections in the system message', function()
        local dir = vim.fn.tempname()
        vim.fn.mkdir(dir .. '/skills/myskill', 'p')
        vim.fn.writefile({ 'Important context here' }, dir .. '/AGENTS.md')
        vim.fn.writefile({
            '---',
            'name: myskill',
            'description: Does myskill things',
            '---',
            'Body',
        }, dir .. '/skills/myskill/SKILL.md')

        child.lua(string.format(
            [[
            require('slopcode.ext.context').setup({ paths = { %s } })
            require('slopcode.ext.skills').setup({ paths = { %s } })
        ]],
            vim.inspect(dir .. '/AGENTS.md'),
            vim.inspect(dir .. '/skills')
        ))
        run_turn('hi')

        local system = child.lua_get('_G.__system') or ''
        vim.fn.delete(dir, 'rf')
        MiniTest.expect.no_equality(system:find('<project_context>', 1, true), nil)
        MiniTest.expect.no_equality(system:find('Important context here', 1, true), nil)
        MiniTest.expect.no_equality(system:find('<available_skills>', 1, true), nil)
        MiniTest.expect.no_equality(system:find('myskill', 1, true), nil)
    end)

    it('toggle() without any extension setup leaves tools bash only', function()
        child.lua("require('slopcode').toggle()")
        local tools = child.lua([[
            local names = {}
            for name in pairs(require('slopcode.config').tools) do
                names[#names + 1] = name
            end
            table.sort(names)
            return names
        ]])
        MiniTest.expect.equality(tools, { 'bash' })
    end)
end)

-----------------------------------------------------------------------
-- Tests: compaction through the agent loop
-----------------------------------------------------------------------

describe('agent compaction hook', function()
    it('compacts, clears and replays before streaming', function()
        child.lua([[
            _G.__ctx_window = 10
            require('slopcode.ext.compaction').setup()
            local agent = require('slopcode.agent')
            for i = 1, 10 do
                table.insert(agent.messages(), {
                    role = i % 2 == 0 and 'assistant' or 'user',
                    content = string.rep('hello world ', 10) .. i,
                })
            end
        ]])
        run_turn('hi')

        local events = get_events()
        local compact_i = find_event(events, function(e)
            return e.type == 'status' and e.content == 'Compacting context...'
        end)
        local clear_i = find_event(events, function(e)
            return e.type == 'clear'
        end)
        MiniTest.expect.no_equality(compact_i, nil)
        MiniTest.expect.no_equality(clear_i, nil)
        MiniTest.expect.equality(compact_i < clear_i, true)
        local _, replay = find_event(events, function(e)
            return e.type == 'user_message' and e.content and e.content:match('^%[Previous conversation summary%]')
        end)
        MiniTest.expect.no_equality(replay, nil)

        local sent = child.lua([[
            local out = {}
            for _, m in ipairs(_G.__calls[1].messages) do
                out[#out + 1] = m.content
            end
            return out
        ]])
        MiniTest.expect.equality(#sent, 8) -- system + summary + 6 recent
        MiniTest.expect.no_equality(sent[2]:find('summary', 1, true), nil)
    end)
end)
