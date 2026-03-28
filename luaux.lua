local codeblocks = {}
local loaded_modules = {}
local run_block

-- runtime mode: server/client/all (default all)
local MODE = (arg and arg[1]) or os.getenv('LUAUX_MODE') or 'all'
MODE = MODE:lower()

local function parse_module(path)
    local f = io.open(path, 'r')
    if not f then
        error('Module not found: ' .. tostring(path))
    end
    local lines = {}
    for line in f:lines() do
        lines[#lines+1] = line
    end
    f:close()

    local module_blocks = {}
    local i = 1
    while i <= #lines do
        local line = lines[i]:gsub('^%s*(.-)%s*$', '%1')
        local name, specs = line:match('^Codeblock%s+(%w+)%s*%[([^%]]*)%]$')
        if name then
            local block_lines = {}
            i = i + 1
            while i <= #lines do
                local l = lines[i]:gsub('^%s*(.-)%s*$', '%1')
                if l == 'end' then break end
                block_lines[#block_lines+1] = l
                i = i + 1
            end
            local params = {}
            for p in (specs or ''):gmatch('[^,]+') do
                p = p:gsub('^%s*(.-)%s*$', '%1')
                if p ~= '' then params[#params+1] = p end
            end
            module_blocks[name] = {lines = block_lines, params = params}
        else
            i = i + 1
        end
    end
    return module_blocks
end

local function require_module(path)
    path = tostring(path)
    if not path:match('%-m%.luaux$') then
        error('Can only require module files with -m.luaux suffix: ' .. tostring(path))
    end
    if loaded_modules[path] then
        return loaded_modules[path]
    end

    local module_blocks = parse_module(path)
    local module = {}

    local function module_call_block(name, arg)
        local block = module_blocks[name]
        if not block then
            error('Module block not found: ' .. tostring(name))
        end
        local mod_env = {
            output = output,
            log = output,
            Wait = Wait,
            Delay = Delay,
            script = { parent = setmetatable({}, {__index = function(_,k) return k end})},
            run = setmetatable({}, { __index = function() return function(...) return ... end end }),
            New = {
                Upper = function(s) return tostring(s):upper() end,
                Split = function(str, sep)
                    local t = {}
                    local s_val = tostring(str)
                    sep = sep or ','
                    for part in s_val:gmatch('[^'..sep..']+') do
                        table.insert(t, part)
                    end
                    return t
                end,
                Round = function(n,d)
                    n = tonumber(n) or 0; d = tonumber(d) or 0
                    local f = 10^d
                    return math.floor(n*f+0.5)/f
                end,
                Max = function(...) return math.max(...) end,
                ArrayRange = function(a,b)
                    a = tonumber(a) or 0; b = tonumber(b) or 0
                    local arr = {}
                    for i = a, b do arr[#arr+1] = i end
                    return arr
                end,
                TableLen = function(tbl) if type(tbl)~='table' then return 0 end local n=0 for _ in pairs(tbl) do n=n+1 end return n end,
                IsString = function(v) return type(v)=='string' end,
                FileWrite = function(p,txt) local f,e=io.open(tostring(p),'w'); if not f then return false,e end; f:write(tostring(txt)); f:close(); return true end,
                Get = function(k) return mod_env.arg end,
            },
            arg = arg,
        }

        if block.params then
            if #block.params == 1 then
                mod_env[block.params[1]] = arg
            elseif type(arg) == 'table' then
                for i, name in ipairs(block.params) do
                    mod_env[name] = arg[i]
                end
            end
        end

        run_block(block.lines, mod_env, module_blocks)
    end

    setmetatable(module, {
        __index = function(_, key)
            return function(arg)
                return module_call_block(key, arg)
            end
        end
    })

    loaded_modules[path] = module
    return module
end

local function format_value(v, indent)
    indent = indent or 0
    if type(v) == 'table' then
        local pad = string.rep('    ', indent)
        local lines = {pad .. '['}
        for k, val in pairs(v) do
            local key = tostring(k)
            local formatted
            if type(val) == 'table' then
                formatted = format_value(val, indent + 1)
            elseif type(val) == 'string' then
                formatted = string.format('"%s"', val)
            elseif type(val) == 'boolean' then
                formatted = tostring(val)
            else
                formatted = tostring(val)
            end
            lines[#lines+1] = string.format('%s    [%s] = %s', pad, key, formatted)
        end
        lines[#lines+1] = pad .. ']'
        return table.concat(lines, '\n')
    elseif type(v) == 'string' then
        return string.format('"%s"', v)
    elseif type(v) == 'boolean' then
        return tostring(v)
    else
        return tostring(v)
    end
end

local function output(v)
    print(format_value(v))
end

local function split_lines(code)
    local lines = {}
    for line in tostring(code):gmatch('[^\r\n]+') do
        lines[#lines+1] = line
    end
    return lines
end

local function Wait(seconds)
    seconds = tonumber(seconds) or 0
    if seconds <= 0 then return end
    if package.config:sub(1,1) == '\\' then
        os.execute('ping -n ' .. math.max(1, math.floor(seconds + 0.5) + 1) .. ' localhost >nul')
    else
        os.execute('sleep ' .. tostring(seconds))
    end
end

local Delay = Wait

local function eval_expr(expr, env)
    local chunk, err = load('return ' .. expr, 'eval', 't', env)
    if not chunk then
        chunk, err = load(expr, 'eval', 't', env)
        if not chunk then
            error('Evaluation error: ' .. tostring(err))
        end
    end
    return chunk()
end

run_block = function(lines, env, block_table)
    block_table = block_table or codeblocks
    env = env or {
        output = output,
        log = output,
        Wait = Wait,
        Delay = Delay,
        Script = {},
        run = setmetatable({}, { __index = function() return function(...) return ... end end }),
        require = require_module,
        script = { parent = setmetatable({}, {__index = function(_, k) return k end}) },
        New = {
            Upper = function(s) return tostring(s):upper() end,
            Split = function(str, sep)
                local t = {}
                local s = tostring(str)
                sep = sep or ','
                if sep == '' then
                    for c in s:gmatch('.') do table.insert(t, c) end
                    return t
                end
                local pattern = '([^' .. sep .. ']*)' .. sep .. '?'-- simple split
                for part in s:gmatch('[^' .. sep .. ']+') do
                    table.insert(t, part)
                end
                return t
            end,
            Round = function(num, decimals)
                num = tonumber(num) or 0
                decimals = tonumber(decimals) or 0
                local factor = 10 ^ decimals
                return math.floor(num * factor + 0.5) / factor
            end,
            Max = function(...) return math.max(...) end,
            ArrayRange = function(a,b)
                a = tonumber(a) or 0
                b = tonumber(b) or 0
                local arr = {}
                for i = a, b do arr[#arr+1] = i end
                return arr
            end,
            TableLen = function(t) if type(t) ~= 'table' then return 0 end local n=0 for _ in pairs(t) do n=n+1 end return n end,
            IsString = function(v) return type(v)=='string' end,
            FileWrite = function(path, txt)
                local f,err = io.open(tostring(path),'w')
                if not f then return false, err end
                f:write(tostring(txt)); f:close(); return true
            end,
            Get = function(k) return env.arg end,
            Repeat = function(cnt, code)
                cnt = tonumber(cnt) or 0
                if type(code) ~= 'string' then return end
                for i = 1, cnt do
                    env.arg = i
                    run_block(split_lines(code), env)
                end
            end,
        }
    }

    env.Script = setmetatable({}, {
        __index = function(_, key)
            return function(arg)
                local block = codeblocks[key]
                if not block then
                    error('Codeblock not found: ' .. key)
                end
                local block_env = setmetatable({arg = arg}, {__index = env})
                if block.params then
                    if #block.params == 1 then
                        block_env[block.params[1]] = arg
                    elseif type(arg) == 'table' then
                        for i, name in ipairs(block.params) do
                            block_env[name] = arg[i]
                        end
                    end
                end
                run_block(block.lines, block_env)
            end
        end
    })

    local i = 1
    while i <= #lines do
        local line = lines[i]:gsub('^%s*(.-)%s*$', '%1')
        -- support multiline long string literal block for Repeat or expression
        if line:find('%[%[') and not line:find('%]%]') then
            local combined = line
            local j = i + 1
            while j <= #lines do
                combined = combined .. '\n' .. lines[j]
                if lines[j]:find('%]%]') then
                    break
                end
                j = j + 1
            end
            if j > #lines then
                error('Unfinished long string literal')
            end
            line = combined
            i = j
        end

        if line == '' or line == 'end' or line == 'end>' then
            i = i + 1
            goto continue
        end

        if line:match('^Codeblock%s+%w+%s*%[[^%]]*%]$') then
            -- Define codeblocks in parse_file phase, skip at runtime
            i = i + 1
            goto continue
        end

        if line:match('^new%.function%s+%w+%s*%(') then
            local depth = 1
            i = i + 1
            while i <= #lines do
                local l = lines[i]:gsub('^%s*(.-)%s*$', '%1')
                if l:match('^new%.function') then
                    depth = depth + 1
                elseif l:match('^if%s+.+%s+then%?=?$') or l:match('^while%s+.+%s+do$') or l:match('^for%s+.+%s+do$') then
                    depth = depth + 1
                elseif l == 'end>' or l == 'end' then
                    depth = depth - 1
                    if depth == 0 then
                        break
                    end
                end
                i = i + 1
            end
            i = i + 1
            goto continue
        end

        if line:match('^run%.') then
            i = i + 1
            goto continue
        end

        local output_expr = line:match('^output%s*%((.+)%)$')
        if output_expr then
            local value = eval_expr(output_expr, env)
            output(value)
            i = i + 1
            goto continue
        end

        if line:match('^Wait%s*%(%s*%)$') then
            Wait(0)
            i = i + 1
            goto continue
        end

        if line:match('^Delay%s*%(%s*%)$') then
            Delay(0)
            i = i + 1
            goto continue
        end

        -- require calls
        local req_var, req_expr = line:match('^local%s+(%w+)%s*=%s*require%((.+)%)$')
        if req_var then
            local path = eval_expr(req_expr, env)
            env[req_var] = require_module(path)
            i = i + 1
            goto continue
        end

        local req_call = line:match('^require%((.+)%)$')
        if req_call then
            local path = eval_expr(req_call, env)
            require_module(path)
            i = i + 1
            goto continue
        end

        local script_call, arg = line:match('^Script%.([%w_]+)%s*%[(.+)%]$')
        if script_call then
            local argval = tonumber(arg) or (arg:match('^"(.*)"$') or arg)
            local f = env.Script[script_call]
            f(argval)
            i = i + 1
            goto continue
        end

        local modname, blockname, modarg = line:match('^(%w+)%.([%w_]+)%s*%[(.+)%]$')
        if modname and blockname and modname ~= 'Script' then
            local moduleObj = env[modname]
            if type(moduleObj) == 'table' and moduleObj[blockname] then
                local argval = tonumber(modarg) or (modarg:match('^"(.*)"$') or modarg)
                moduleObj[blockname](argval)
                i = i + 1
                goto continue
            end
        end

        if line:match('^if%s+.+%s+then%?=?$') then
            local branches = {}
            local cond = line:match('^if%s+(.+)%s+then%?=?$')
            branches[#branches+1] = {cond = cond, lines = {}}
            i = i + 1
            while i <= #lines do
                local l = lines[i]:gsub('^%s*(.-)%s*$', '%1')
                if l:match('^%?elseif%s+.+%s+then%?=?$') then
                    local c = l:match('^%?elseif%s+(.+)%s+then%?=?$')
                    branches[#branches+1] = {cond = c, lines = {}}
                elseif l:match('^%?else$') then
                    branches[#branches+1] = {cond = 'true', lines = {}}
                elseif l == 'end' or l == 'end>' then
                    break
                else
                    branches[#branches].lines[#branches[#branches].lines+1] = l
                end
                i = i + 1
            end

            local executed = false
            for _, b in ipairs(branches) do
                if not executed then
                    local truth = b.cond == 'true' and true or eval_expr(b.cond, env)
                    if truth then
                        run_block(b.lines, env)
                        executed = true
                    end
                end
            end
            i = i + 1
            goto continue
        end

        local lvar, lexpr = line:match('^local%s+(%w+)%s*=%s*(.+)$')
        if lvar then
            env[lvar] = eval_expr(lexpr, env)
            i = i + 1
            goto continue
        end

        local var, expr = line:match('^(%w+)%s*=%s*(.+)$')
        if var then
            env[var] = eval_expr(expr, env)
            i = i + 1
            goto continue
        end

        eval_expr(line, env)
        i = i + 1
        ::continue::
    end
end

local function parse_file(path)
    local lines = {}
    for line in io.lines(path) do
        lines[#lines+1] = line
    end

    local main_lines = {}
    local i = 1
    while i <= #lines do
        local line = lines[i]:gsub('^%s*(.-)%s*$', '%1')
        local name, specs = line:match('^Codeblock%s+(%w+)%s*%[([^%]]*)%]$')
        if name then
            local block_lines = {}
            i = i + 1
            while i <= #lines do
                local l = lines[i]:gsub('^%s*(.-)%s*$', '%1')
                if l == 'end' then break end
                block_lines[#block_lines+1] = l
                i = i + 1
            end
            local params = {}
            for p in (specs or ''):gmatch('[^,]+') do
                p = p:gsub('^%s*(.-)%s*$', '%1')
                if p ~= '' then params[#params+1] = p end
            end
            codeblocks[name] = {lines = block_lines, params = params}
            i = i + 1
        else
            main_lines[#main_lines+1] = line
            i = i + 1
        end
    end

    run_block(main_lines)
end

for file in io.popen('dir /b *.luaux'):lines() do
    local is_module = file:match('%-m%.luaux$')
    local is_server = file:match('%-s%.luaux$')
    local is_client = file:match('%-c%.luaux$')

    if not is_module and not is_server and not is_client then
        print('[error]: define your script -s server -c client -m module example "example-s.luaux"')
        -- explicitly skip plain .luaux (no suffix) for strict mode behavior
    elseif is_module then
        -- modules are only loaded with require(), not auto-run
    else
        local run_file = false
        if MODE == 'all' then
            run_file = true
        elseif MODE == 'server' then
            run_file = is_server
        elseif MODE == 'client' then
            run_file = is_client
        end

        if run_file then
            local display_name = file
            if is_server then
                display_name = display_name:gsub('%-s%.luaux$', '.luaux')
                print('Running server.Luaux file:' .. display_name)
            elseif is_client then
                display_name = display_name:gsub('%-c%.luaux$', '.luaux')
                print('Running client.Luaux file:' .. display_name)
            end
            parse_file(file)
        end
    end
end
