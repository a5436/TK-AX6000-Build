-- Only the transport to rpcd lives here. The Rust caller validates the envelope.
local json = require "luci.jsonc"
local ubus = require "ubus"
local edit = json.parse(io.read("*a"))
if type(edit) ~= "table" then os.exit(1) end
if type(edit.session) ~= "string" or #edit.session ~= 32 or
   not edit.session:match("^%x+$") or edit.session:match("^0+$") or
   type(edit.section) ~= "string" or not edit.section:match("^[%w_%-]+$") then os.exit(1) end
local allowed = { name=true, mac=true, mac2=true, node=true }
if not allowed[edit.option] then os.exit(1) end
local bus = assert(ubus.connect())
local function call(method, extra)
  extra.config = "passwall_smart"
  extra.section = edit.section
  extra.ubus_rpc_session = edit.session
  return bus:call("uci", method, extra)
end
local row = call("get", {})
if not row or type(row.values) ~= "table" or row.values[".type"] ~= "binding" then os.exit(1) end
if edit.value == nil then
  if row.values[edit.option] == nil then os.exit(0) end
  call("delete", { option = edit.option })
elseif type(edit.value) == "string" then
  call("set", { values = { [edit.option] = edit.value } })
end
-- ubus may return no payload on success. Re-read the same session's delta.
local saved = call("get", {})
if not saved or type(saved.values) ~= "table" or
   saved.values[edit.option] ~= edit.value then os.exit(1) end
