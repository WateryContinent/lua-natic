-- Private JSON codec for mod-manager messages and metadata. Never require the
-- global 'json' module: mods can replace it with code that needs game globals.
local M = {}
M.null = {}
local array_mt = {}

local escapes = {['"'] = '\\"', ['\\'] = '\\\\', ['\b'] = '\\b',
    ['\f'] = '\\f', ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t'}
local function quote(value)
    return '"' .. value:gsub('[%z\1-\31\\"]', function(char)
        return escapes[char] or string.format('\\u%04x', char:byte())
    end) .. '"'
end

function M.encode(value)
    local active = {}
    local function encode(item, depth)
        assert(depth <= 128, 'JSON nesting limit exceeded')
        if item == nil or item == M.null then return 'null' end
        local kind = type(item)
        if kind == 'string' then return quote(item) end
        if kind == 'boolean' then return item and 'true' or 'false' end
        if kind == 'number' then
            assert(item == item and item ~= math.huge and item ~= -math.huge, 'Cannot encode non-finite JSON number')
            return (string.format('%.17g', item):gsub(',', '.'))
        end
        assert(kind == 'table', 'Unsupported JSON value: ' .. kind)
        assert(not active[item], 'Cannot encode cyclic JSON table')
        active[item] = true
        local count, maximum, array = 0, 0, true
        for key in pairs(item) do
            count = count + 1
            if type(key) ~= 'number' or key < 1 or key % 1 ~= 0 then array = false
            else maximum = math.max(maximum, key) end
        end
        array = array and count == maximum and (count > 0 or getmetatable(item) == array_mt)
        local parts = {}
        if array then
            for i = 1, maximum do parts[i] = encode(item[i], depth + 1) end
        else
            for key, child in pairs(item) do
                assert(type(key) == 'string', 'JSON object keys must be strings')
                parts[#parts + 1] = quote(key) .. ':' .. encode(child, depth + 1)
            end
        end
        active[item] = nil
        return (array and '[' or '{') .. table.concat(parts, ',') .. (array and ']' or '}')
    end
    return encode(value, 0)
end

local function utf8(code)
    if code < 128 then return string.char(code) end
    if code < 2048 then return string.char(192 + math.floor(code / 64), 128 + code % 64) end
    if code < 65536 then
        return string.char(224 + math.floor(code / 4096), 128 + math.floor(code / 64) % 64, 128 + code % 64)
    end
    return string.char(240 + math.floor(code / 262144), 128 + math.floor(code / 4096) % 64,
        128 + math.floor(code / 64) % 64, 128 + code % 64)
end

function M.decode(source)
    assert(type(source) == 'string', 'JSON input must be a string')
    local position, length = 1, #source
    if source:sub(1, 3) == '\239\187\191' then position = 4 end
    local function fail(message)
        error('Invalid JSON at byte ' .. position .. ': ' .. message, 0)
    end
    local function skip()
        while position <= length and source:sub(position, position):match('[ \t\r\n]') do
            position = position + 1
        end
    end
    local function hex_code()
        local hex = source:sub(position, position + 3)
        if not hex:match('^%x%x%x%x$') then fail('expected four hexadecimal digits') end
        position = position + 4
        return tonumber(hex, 16)
    end
    local function string_value()
        position = position + 1
        local start, parts = position, {}
        while position <= length do
            local byte = source:byte(position)
            if byte == 34 then
                parts[#parts + 1] = source:sub(start, position - 1)
                position = position + 1
                return table.concat(parts)
            elseif byte == 92 then
                parts[#parts + 1] = source:sub(start, position - 1)
                position = position + 1
                local escape = source:sub(position, position)
                position = position + 1
                if escape == 'u' then
                    local code = hex_code()
                    if code >= 55296 and code <= 56319 then
                        if source:sub(position, position + 1) ~= '\\u' then fail('missing low surrogate') end
                        position = position + 2
                        local low = hex_code()
                        if low < 56320 or low > 57343 then fail('invalid low surrogate') end
                        code = 65536 + (code - 55296) * 1024 + low - 56320
                    elseif code >= 56320 and code <= 57343 then fail('unexpected low surrogate') end
                    parts[#parts + 1] = utf8(code)
                else
                    local decoded = ({['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b',
                        f = '\f', n = '\n', r = '\r', t = '\t'})[escape]
                    if not decoded then fail('unknown string escape') end
                    parts[#parts + 1] = decoded
                end
                start = position
            elseif byte < 32 then fail('unescaped control character')
            else position = position + 1 end
        end
        fail('unterminated string')
    end
    local function number_value()
        local start = position
        if source:sub(position, position) == '-' then position = position + 1 end
        local function digits()
            local first = position
            while source:sub(position, position):match('%d') do position = position + 1 end
            if position == first then fail('expected digit') end
        end
        if source:sub(position, position) == '0' then position = position + 1 else digits() end
        if source:sub(position, position) == '.' then position = position + 1; digits() end
        local exponent = source:sub(position, position)
        if exponent == 'e' or exponent == 'E' then
            position = position + 1
            local sign = source:sub(position, position)
            if sign == '+' or sign == '-' then position = position + 1 end
            digits()
        end
        local value = tonumber(source:sub(start, position - 1))
        if not value or value ~= value or value == math.huge or value == -math.huge then fail('invalid number') end
        return value
    end
    local parse
    parse = function(depth)
        if depth > 128 then fail('nesting limit exceeded') end
        skip()
        local char = source:sub(position, position)
        if char == '"' then return string_value() end
        if char == '-' or char:match('%d') then return number_value() end
        if char == '[' or char == '{' then
            local array = char == '['
            local result = array and setmetatable({}, array_mt) or {}
            local ending, count = array and ']' or '}', 0
            position = position + 1
            skip()
            if source:sub(position, position) == ending then position = position + 1; return result end
            while true do
                local key
                if array then count = count + 1; key = count
                else
                    skip()
                    if source:sub(position, position) ~= '"' then fail('expected object key') end
                    key = string_value()
                    skip()
                    if source:sub(position, position) ~= ':' then fail('expected colon') end
                    position = position + 1
                end
                result[key] = parse(depth + 1)
                skip()
                local separator = source:sub(position, position)
                position = position + 1
                if separator == ending then return result end
                if separator ~= ',' then fail('expected comma or closing bracket') end
            end
        end
        for literal, value in pairs({['true'] = true, ['false'] = false, ['null'] = M.null}) do
            if source:sub(position, position + #literal - 1) == literal then
                position = position + #literal
                return value
            end
        end
        fail('expected value')
    end
    local result = parse(0)
    skip()
    if position <= length then fail('trailing input') end
    return result
end

return M
