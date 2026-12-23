local api = require "luci.passwall.api"
local dispatcher = require "luci.dispatcher"

-- Page links have to stay inside whichever menu owns them: the TK firmware
-- nests this page in its own tabbed 设备绑定 page, a plain Kwrt install keeps it
-- under PassWall. Action endpoints are not moved.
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
  -- Actions never move, but their namespace does: the customer account has no
  -- PassWall ACL, so the controller mirrors them under admin/phone/do and this
  -- helper has to agree with it.
  return require("luci.controller.passwall_smart").action_url(unpack(args))
end

local loader = assert(loadfile("/usr/lib/lua/luci/model/cbi/passwall/client/node_list.lua"))
setfenv(loader, getfenv(1))
-- PassWall's own list code redirects through the API module as well, so the
-- module has to agree with the paths above or a redirect lands on a page the
-- customer account cannot open.
api.url = smart_url
local map = loader()
map.api = setmetatable({ url = smart_url }, { __index = api })
local import = map:section(SimpleSection)
import.template = "passwall_smart/socks_import_button"
local dropdowns = map:section(SimpleSection)
dropdowns.template = "passwall_smart/dropdown_fix"
-- Deleting a node is one click away and can take a bound phone offline, so this
-- section only adds a confirmation in front of the list's own buttons.
local confirm = map:section(SimpleSection)
confirm.template = "passwall_smart/node_delete_confirm"
return map
