-- Validate an archive and strip its repository wrapper without executing Lua.
local M = {}
local MAX_ARCHIVE, MAX_EXPANDED = 128 * 1024 * 1024, 512 * 1024 * 1024

local function number(s, p, size)
    assert(p >= 1 and p + size - 1 <= #s, 'Truncated ZIP')
    local value = 0
    for i = size - 1, 0, -1 do value = value * 256 + s:byte(p + i) end
    return value
end

local function bytes(value, size)
    local out = {}
    for i = 1, size do out[i] = string.char(value % 256); value = math.floor(value / 256) end
    return table.concat(out)
end

local function safe_path(path)
    assert(#path > 0 and #path <= 1024 and not path:find('[%c\\:]') and path:sub(1, 1) ~= '/', 'Unsafe ZIP path')
    for part in path:gmatch('[^/]+') do assert(part ~= '.' and part ~= '..', 'Unsafe ZIP path') end
    local lower = path:lower()
    assert(not lower:match('%.dll$') and not lower:match('%.dylib$') and not lower:match('%.so[%d%.]*$')
        and not lower:match('%.exe$') and not lower:match('%.nro$'), 'Native binaries are not supported. Use a Lua-only mod archive.')
end

function M.prepare(raw, fallback)
    assert(type(raw) == 'string' and #raw <= MAX_ARCHIVE, 'ZIP exceeds the 128 MiB limit')
    local ending
    for i = #raw - 21, math.max(1, #raw - 65557), -1 do
        if raw:sub(i, i + 3) == 'PK\005\006' and i + 21 + number(raw, i + 20, 2) == #raw then ending = i; break end
    end
    assert(ending, 'Not a supported ZIP archive')
    assert(number(raw, ending + 4, 2) == 0 and number(raw, ending + 6, 2) == 0, 'Split ZIPs are not supported')
    local count = number(raw, ending + 10, 2)
    assert(count > 0 and count < 50000 and count == number(raw, ending + 8, 2), 'Unsupported ZIP entry count')
    local position, central_size = number(raw, ending + 16, 4) + 1, number(raw, ending + 12, 4)
    assert(position + central_size == ending, 'ZIP64 or prefixed archives are not supported')
    local central_start, entries, seen, expanded = position, {}, {}, 0
    for _ = 1, count do
        assert(raw:sub(position, position + 3) == 'PK\001\002', 'Invalid ZIP directory')
        local flags, method = number(raw, position + 8, 2), number(raw, position + 10, 2)
        local compressed, size = number(raw, position + 20, 4), number(raw, position + 24, 4)
        local name_length, extra, comment = number(raw, position + 28, 2), number(raw, position + 30, 2), number(raw, position + 32, 2)
        local path = raw:sub(position + 46, position + 45 + name_length)
        assert(#path == name_length, 'Truncated ZIP filename')
        safe_path(path)
        assert(flags % 2 == 0 and (method == 0 or method == 8), 'Encrypted or unsupported ZIP compression')
        local mode = math.floor(number(raw, position + 38, 4) / 65536)
        local kind = math.floor(mode / 4096)
        assert(kind == 0 or kind == 4 or kind == 8, 'Links and special files are not allowed in mods')
        assert(not seen[path:lower()], 'Duplicate ZIP filename: ' .. path)
        seen[path:lower()] = true
        expanded = expanded + size
        assert(size <= 64 * 1024 * 1024 and expanded <= MAX_EXPANDED, 'Expanded mod is too large')
        local offset = number(raw, position + 42, 4) + 1
        assert(raw:sub(offset, offset + 3) == 'PK\003\004', 'Invalid ZIP file header')
        local local_name, local_extra = number(raw, offset + 26, 2), number(raw, offset + 28, 2)
        assert(raw:sub(offset + 30, offset + 29 + local_name) == path and number(raw, offset + 8, 2) == method, 'Inconsistent ZIP headers')
        local start = offset + 30 + local_name + local_extra
        assert(start + compressed <= central_start, 'Invalid ZIP file range')
        if path:sub(-1) ~= '/' and not path:match('(^|/)__MACOSX/') and not path:match('/%.') and path:sub(1, 1) ~= '.' and not path:match('^__MACOSX/') then
            entries[#entries + 1] = {path = path, method = method, size = size, compressed = compressed,
                crc = number(raw, position + 16, 4), start = start}
        end
        position = position + 46 + name_length + extra + comment
        assert(position <= ending, 'Truncated ZIP directory')
    end
    assert(position == ending, 'Invalid ZIP directory length')

    local fs, json = love.filesystem, require('portable_loader.mod_json')
    local data = fs.newFileData(raw, 'lua-natic-import.zip')
    local prefix = '_lua_natic_inspect_' .. math.random(100000, 999999)
    assert(fs.mount(data, prefix, true), 'Could not open ZIP')
    local ok, metadata, root = pcall(function()
        local candidates = {}
        for _, e in ipairs(entries) do
            if e.size < 256 * 1024 and e.path:lower():match('%.json$') then
                local decoded, value = pcall(json.decode, fs.read(prefix .. '/' .. e.path))
                if decoded and type(value) == 'table' and type(value.id) == 'string' and (value.main_file or value.prefix or value.name) then
                    candidates[#candidates + 1] = {meta = value, root = e.path:match('^(.*[/])') or ''}
                end
            end
        end
        if #candidates == 0 then
            for _, e in ipairs(entries) do
                if e.size < 256 * 1024 and e.path:match('%.lua$') then
                    local header = (fs.read(prefix .. '/' .. e.path) or ''):sub(1, 8192)
                    local id = header:match('%-%-%- MOD_ID:%s*([^\r\n]+)')
                    if id then candidates[#candidates + 1] = {root = e.path:match('^(.*[/])') or '', meta = {
                        id = id, name = header:match('%-%-%- MOD_NAME:%s*([^\r\n]+)') or id,
                        version = header:match('%-%-%- VERSION:%s*([^\r\n]+)') or 'Unknown'}} end
                end
            end
        end
        assert(#candidates > 0, 'No Steamodded mod metadata found. Import one mod per ZIP, including its JSON or Lua header.')
        table.sort(candidates, function(a, b) return #a.root < #b.root end)
        local chosen = candidates[1]
        for _, candidate in ipairs(candidates) do
            assert(candidate.root:sub(1, #chosen.root) == chosen.root and
                (candidate.root ~= chosen.root or candidate.meta.id == chosen.meta.id), 'ZIP contains several mods; import them separately')
        end
        assert(chosen.meta.id:match('^[%w_%-]+$') and #chosen.meta.id <= 100, 'Unsupported mod ID')
        assert(chosen.meta.id:lower() ~= 'steamodded' and chosen.meta.id:lower() ~= 'smods', 'Update Steamodded with the installer')
        assert(chosen.meta.id ~= 'Amulet', 'Amulet needs installer patches. Add or update it with the installer.')
        return chosen.meta, chosen.root
    end)
    fs.unmount(data)
    assert(ok, metadata)
    local chunks, directory, offset = {}, {}, 0
    for _, e in ipairs(entries) do
        if e.path:sub(1, #root) == root then
            local path = e.path:sub(#root + 1)
            safe_path(path)
            local flags = 2048 -- UTF-8 names; sizes are in the new headers.
            local header = 'PK\003\004' .. bytes(20, 2) .. bytes(flags, 2) .. bytes(e.method, 2)
                .. bytes(0, 4) .. bytes(e.crc, 4) .. bytes(e.compressed, 4) .. bytes(e.size, 4)
                .. bytes(#path, 2) .. bytes(0, 2) .. path
            chunks[#chunks + 1] = header
            chunks[#chunks + 1] = raw:sub(e.start, e.start + e.compressed - 1)
            directory[#directory + 1] = 'PK\001\002' .. bytes(20, 2) .. bytes(20, 2) .. bytes(flags, 2) .. bytes(e.method, 2)
                .. bytes(0, 4) .. bytes(e.crc, 4) .. bytes(e.compressed, 4) .. bytes(e.size, 4)
                .. bytes(#path, 2) .. bytes(0, 2) .. bytes(0, 2) .. bytes(0, 2) .. bytes(0, 2)
                .. bytes(0, 4) .. bytes(offset, 4) .. path
            offset = offset + #header + e.compressed
        end
    end
    local central = table.concat(directory)
    chunks[#chunks + 1] = central
    chunks[#chunks + 1] = 'PK\005\006' .. bytes(0, 4) .. bytes(#directory, 2) .. bytes(#directory, 2)
        .. bytes(#central, 4) .. bytes(offset, 4) .. bytes(0, 2)
    return table.concat(chunks), {id = metadata.id, name = tostring(metadata.name or fallback or metadata.id),
        version = tostring(metadata.version or 'Unknown'), dependencies = metadata.dependencies}
end

return M
