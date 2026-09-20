-- HTTPS runs only on the mod worker. Native system clients retain TLS validation.
local M = {}
local LIMIT = 128 * 1024 * 1024

local function apple(url)
    local ffi = require('ffi')
    pcall(ffi.cdef, [[
        void *objc_getClass(const char *name);
        void *sel_registerName(const char *name);
        void *objc_msgSend(void *object, void *selector, ...);
    ]])
    local objc = ffi.load('/usr/lib/libobjc.A.dylib')
    local foundation = ffi.load('/System/Library/Frameworks/Foundation.framework/Foundation')
    local function send(signature, object, selector, ...)
        return ffi.cast(signature, objc.objc_msgSend)(object, objc.sel_registerName(selector), ...)
    end
    local function object(receiver, selector, ...)
        if select('#', ...) == 0 then
            return send('void *(*)(void *, void *)', receiver, selector)
        end
        return send('void *(*)(void *, void *, void *)', receiver, selector, ...)
    end
    local pool = object(object(objc.objc_getClass('NSAutoreleasePool'), 'alloc'), 'init')
    local ok, result = pcall(function()
        local string_url = send('void *(*)(void *, void *, const char *)', objc.objc_getClass('NSString'), 'stringWithUTF8String:', url)
        local native_url = object(objc.objc_getClass('NSURL'), 'URLWithString:', string_url)
        local request = object(objc.objc_getClass('NSMutableURLRequest'), 'requestWithURL:', native_url)
        assert(request ~= nil, 'Could not create download request')
        local function header(name, value)
            local key = send('void *(*)(void *, void *, const char *)', objc.objc_getClass('NSString'), 'stringWithUTF8String:', name)
            local text = send('void *(*)(void *, void *, const char *)', objc.objc_getClass('NSString'), 'stringWithUTF8String:', value)
            send('void (*)(void *, void *, void *, void *)', request, 'setValue:forHTTPHeaderField:', text, key)
        end
        header('User-Agent', 'Lua-natic/0.2.12')
        header('Accept', 'application/vnd.github+json')
        send('void (*)(void *, void *, double)', request, 'setTimeoutInterval:', 90)
        local response, failure = ffi.new('void *[1]'), ffi.new('void *[1]')
        local data = send('void *(*)(void *, void *, void *, void **, void **)', objc.objc_getClass('NSURLConnection'),
            'sendSynchronousRequest:returningResponse:error:', request, response, failure)
        if data == nil then
            local message = failure[0] ~= nil and object(failure[0], 'localizedDescription')
            local text = message and send('const char *(*)(void *, void *)', message, 'UTF8String')
            error(text ~= nil and ffi.string(text) or 'HTTPS download failed')
        end
        local status = tonumber(send('long (*)(void *, void *)', response[0], 'statusCode'))
        assert(status == 200, 'GitHub returned HTTP ' .. tostring(status))
        local size = tonumber(send('unsigned long (*)(void *, void *)', data, 'length'))
        assert(size <= LIMIT, 'Download exceeds 128 MiB')
        return ffi.string(send('const void *(*)(void *, void *)', data, 'bytes'), size)
    end)
    send('void (*)(void *, void *)', pool, 'drain')
    assert(ok, result)
    return result
end

local function windows(path, host)
    local ffi = require('ffi')
    ffi.cdef[[
        void * __stdcall WinHttpOpen(const unsigned short *, unsigned long, const unsigned short *, const unsigned short *, unsigned long);
        void * __stdcall WinHttpConnect(void *, const unsigned short *, unsigned short, unsigned long);
        void * __stdcall WinHttpOpenRequest(void *, const unsigned short *, const unsigned short *, const unsigned short *, const unsigned short *, const unsigned short **, unsigned long);
        int __stdcall WinHttpSetTimeouts(void *, int, int, int, int);
        int __stdcall WinHttpSendRequest(void *, const unsigned short *, unsigned long, void *, unsigned long, unsigned long, uintptr_t);
        int __stdcall WinHttpReceiveResponse(void *, void *);
        int __stdcall WinHttpQueryHeaders(void *, unsigned long, const unsigned short *, void *, unsigned long *, unsigned long *);
        int __stdcall WinHttpReadData(void *, void *, unsigned long, unsigned long *);
        int __stdcall WinHttpCloseHandle(void *);
    ]]
    local http, handles = ffi.load('winhttp'), {}
    local function wide(value)
        local out = ffi.new('unsigned short[?]', #value + 1)
        for i = 1, #value do out[i - 1] = value:byte(i) end
        return out
    end
    local function handle(value)
        assert(value ~= nil, 'Could not open an HTTPS connection')
        handles[#handles + 1] = value
        return value
    end
    local ok, result = pcall(function()
        local session = handle(http.WinHttpOpen(wide('Lua-natic mod manager'), 0, nil, nil, 0))
        http.WinHttpSetTimeouts(session, 15000, 15000, 90000, 90000)
        local connection = handle(http.WinHttpConnect(session, wide(host), 443, 0))
        local request = handle(http.WinHttpOpenRequest(connection, wide('GET'), wide(path), nil, nil, nil, 0x00800000))
        assert(http.WinHttpSendRequest(request, nil, 0, nil, 0, 0, 0) ~= 0, 'Could not send HTTPS request')
        assert(http.WinHttpReceiveResponse(request, nil) ~= 0, 'HTTPS download failed')
        local status, size = ffi.new('unsigned long[1]'), ffi.new('unsigned long[1]', 4)
        assert(http.WinHttpQueryHeaders(request, 0x20000000 + 19, nil, status, size, nil) ~= 0, 'Could not read download status')
        assert(status[0] == 200, 'GitHub returned HTTP ' .. tonumber(status[0]))
        local buffer, received = ffi.new('char[65536]'), ffi.new('unsigned long[1]')
        local parts, total = {}, 0
        while true do
            assert(http.WinHttpReadData(request, buffer, 65536, received) ~= 0, 'Download interrupted')
            local n = tonumber(received[0])
            if n == 0 then break end
            total = total + n
            assert(total <= LIMIT, 'Download exceeds 128 MiB')
            parts[#parts + 1] = ffi.string(buffer, n)
        end
        return table.concat(parts)
    end)
    for i = #handles, 1, -1 do http.WinHttpCloseHandle(handles[i]) end
    assert(ok, result)
    return result
end

local function request(host, path)
    if not love.system then require('love.system') end
    assert(host == 'api.github.com' or host == 'codeload.github.com', 'Unsupported download host')
    assert(type(path) == 'string' and path:sub(1, 1) == '/' and not path:find("[%c'\\]"), 'Invalid request path')
    local url, platform = 'https://' .. host .. path, love.system.getOS()
    local ok, result = pcall(function()
        if platform == 'OS X' or platform == 'iOS' then return apple(url) end
        if platform == 'Windows' then return windows(path, host) end
        if platform == 'Linux' then
            local pipe = assert(io.popen("curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' --user-agent 'Lua-natic/0.2.12' --connect-timeout 15 --max-time 120 --max-filesize 134217728 '" .. url .. "'", 'r'))
            local chunks, size = {}, 0
            while true do
                local chunk = pipe:read(65536)
                if not chunk then break end
                size = size + #chunk
                if size > LIMIT then pipe:close(); error('Download exceeds 128 MiB') end
                chunks[#chunks + 1] = chunk
            end
            local closed = pipe:close()
            assert(closed and size > 0, 'GitHub request failed. Check your connection, wait if rate-limited, and ensure curl is installed.')
            return table.concat(chunks)
        end
        error('Online mods are unavailable on this platform. Import a ZIP instead.')
    end)
    if not ok then
        local message = tostring(result)
        if message:find('HTTP 403', 1, true) or message:find('HTTP 429', 1, true) then
            error('GitHub temporarily refused the request, possibly due to its rate limit. Wait and try again.')
        elseif message:find('HTTP 404', 1, true) then
            error('Repository not found. Online browsing supports public GitHub repositories only.')
        end
        error(message)
    end
    return result
end

local function encoded(value)
    return (value:gsub('[^%w_.~-]', function(character) return string.format('%%%02X', character:byte()) end))
end

function M.download(repo, ref)
    assert(type(repo) == 'string' and repo:match('^[%w_.%-]+/[%w_.%-]+$'), 'Invalid mod repository')
    assert(type(ref) == 'string' and ref:match('^[%w_./%-]+$') and not ref:find('..', 1, true), 'Invalid mod revision')
    return request('codeload.github.com', '/' .. repo .. '/zip/' .. ref)
end

function M.search(query, page)
    assert(type(query) == 'string' and #query <= 120 and not query:find('[%c]'), 'Search must be at most 120 characters')
    query = query:match('^%s*(.-)%s*$')
    page = math.max(1, math.min(33, math.floor(tonumber(page) or 1)))
    local repo = query:gsub('^https://github%.com/', ''):gsub('/+$', ''):gsub('%.git$', '')
    local direct = repo:match('^[%w_.%-]+/[%w_.%-]+$') ~= nil
    local path = direct and ('/repos/' .. repo) or ('/search/repositories?q=' .. encoded(
        query == '' and 'topic:balatro-mod archived:false' or ('balatro ' .. query .. ' in:name,description,readme archived:false'))
        .. '&per_page=30&page=' .. page)
    local raw = request('api.github.com', path)
    assert(#raw <= 4 * 1024 * 1024, 'Search response is too large')
    local payload = require('portable_loader.mod_json').decode(raw)
    assert(type(payload) == 'table', 'Invalid GitHub response')
    local items = direct and {payload} or payload.items
    assert(type(items) == 'table', 'GitHub did not return repository results')
    local rows = {}
    for _, item in ipairs(items) do
        if type(item) == 'table' and item.private == false and not item.disabled
            and type(item.full_name) == 'string' and item.full_name:match('^[%w_.%-]+/[%w_.%-]+$')
            and type(item.default_branch) == 'string' and item.default_branch:match('^[%w_./%-]+$') then
            rows[#rows + 1] = {repo = item.full_name, name = type(item.name) == 'string' and item.name or item.full_name,
                ref = item.default_branch, author = item.full_name:match('^([^/]+)'),
                description = type(item.description) == 'string' and item.description or 'No repository description supplied.',
                stars = tonumber(item.stargazers_count) or 0}
        end
    end
    return {rows = rows, page = page, query = query,
        has_more = not direct and page < 33 and page * 30 < math.min(1000, tonumber(payload.total_count) or 0)}
end

return M
