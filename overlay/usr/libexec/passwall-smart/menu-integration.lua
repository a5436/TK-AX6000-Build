local mode = arg[1] or "install"
local path = "/usr/lib/lua/luci/controller/passwall.lua"
local begin_marker = "-- PASSWALL_PHONE_BINDING_MENU_BEGIN"
local end_marker = "-- PASSWALL_PHONE_BINDING_MENU_END"

local function read_file(name)
  local f = assert(io.open(name, "rb"))
  local data = f:read("*a")
  f:close()
  return data
end

local function write_atomic(data)
  local temporary = path .. ".phone-binding-new"
  local f = assert(io.open(temporary, "wb"))
  f:write(data)
  f:close()
  assert(loadfile(temporary), "generated PassWall controller has invalid Lua syntax")
  assert(os.rename(temporary, path))
end

local function remove_block(data)
  local pattern = "\n%s*%-%- PASSWALL_PHONE_BINDING_MENU_BEGIN.-%-%- PASSWALL_PHONE_BINDING_MENU_END\n"
  return (data:gsub(pattern, "\n", 1))
end

local data = read_file(path)

if mode == "uninstall" then
  if data:find(begin_marker, 1, true) then write_atomic(remove_block(data)) end
  os.execute("rm -rf /tmp/luci-*")
  return
end

if data:find(begin_marker, 1, true) then return end

local anchor = "\nend\n\nlocal function http_write_json"
local position = assert(data:find(anchor, 1, true), "unsupported PassWall controller layout")
local backup = string.format("/root/passwall-controller-before-phone-binding-%s.lua.bak", os.date("%Y%m%d-%H%M%S"))
local bf = assert(io.open(backup, "wb"))
bf:write(data)
bf:close()

local block = [[

        -- PASSWALL_PHONE_BINDING_MENU_BEGIN
        local phone_root = node("admin", "services", appname)
        phone_root.title = _("手机节点绑定")
        phone_root.order = -1
        phone_root.action = alias("admin", "services", appname, "smart_bindings")
        phone_root.dependent = true
        local phone_hidden_pages = {
                "settings", "node_list", "node_subscribe", "other", "haproxy",
                "app_update", "rule", "rule_list", "acl", "log", "server"
        }
        for _, page_name in ipairs(phone_hidden_pages) do
                node("admin", "services", appname, page_name).title = nil
        end
        -- PASSWALL_PHONE_BINDING_MENU_END
]]

data = data:sub(1, position - 1) .. block .. data:sub(position)
write_atomic(data)
os.execute("rm -rf /tmp/luci-*")
