local api = require "luci.passwall.api"
local dispatcher = require "luci.dispatcher"

-- Same rule as the node list: on the TK firmware this editor lives in the
-- tabbed 设备绑定 page, so saving has to land back inside that page.
local function tk_pages()
  local f = io.open("/usr/lib/lua/luci/controller/tk_crossborder.lua", "r")
  if f then f:close(); return true end
  return false
end

local function smart_url(...)
  local args = { ... }
  local name = args[1] or ""
  if tk_pages() then
    if name == "" or name == "node_list" or name == "nodes" then
      args[1] = "nodes"
      return dispatcher.build_url("admin", "phone", "pages", unpack(args))
    elseif name == "node_config" or name == "socks_import" then
      args[1] = name
      return dispatcher.build_url("admin", "phone", "pages", unpack(args))
    end
  end
  -- Same rule as the node list: the actions are mirrored under admin/phone/do
  -- so the customer account can reach them without the PassWall ACL group.
  return require("luci.controller.passwall_smart").action_url(unpack(args))
end

local loader = assert(loadfile("/usr/lib/lua/luci/model/cbi/passwall/client/node_config.lua"))
setfenv(loader, getfenv(1))
-- The editor redirects through the PassWall API module, not through the map's own
-- api table, so patching map.api alone left the redirect pointing at
-- admin/services/passwall/node_list - a path the customer account cannot open.
-- Patch the module for this request; LuCI renders one page per request.
api.url = smart_url
local map = loader()
map.redirect = smart_url("nodes")
map.api = setmetatable({ url = smart_url }, { __index = api })
return map
