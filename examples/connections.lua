-- Trusted Lua registry. Copy to ~/.config/db-connections.lua or point
-- NVIM_DB_CONNECTIONS at this file. Keep it private; it is executable Lua.
-- No credentials are stored here: supply them through your environment.
local user = assert(os.getenv 'SYBASE_USER', 'SYBASE_USER is required')
local password = assert(os.getenv 'SYBASE_PASSWORD', 'SYBASE_PASSWORD is required')
local host = os.getenv 'SYBASE_HOST' or 'localhost'
local port = os.getenv 'SYBASE_PORT' or '5000'
local database = os.getenv 'SYBASE_DATABASE' or 'master'

return {
    ase_dev = ('sybase://%s:%s@%s:%s/%s'):format(user, password, host, port, database),
}
