-- Game source is supplied locally by the user, never shipped in this repo.
local runtime = require('portable_loader.runtime').install()
local source = assert(love.filesystem.read('portable_loader/base_main.lua'))
local chunk, message = runtime.compile(source, '@main.lua')
assert(chunk, message)
chunk()
require('portable_loader.compatibility').install(runtime)
