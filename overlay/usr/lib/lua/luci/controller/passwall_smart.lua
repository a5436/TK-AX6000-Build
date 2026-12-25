module("luci.controller.passwall_smart", package.seeall)

local http = require "luci.http"
local util = require "luci.util"
local uci = require "luci.model.uci"

-- The TK firmware keeps these pages inside its own tabbed 设备绑定 page, a plain
-- Kwrt install keeps them under PassWall's menu. Deciding by the TK controller's
-- presence matches how menu_title() already hides the duplicate entries.
local function tk_pages()
  local f = io.open("/usr/lib/lua/luci/controller/tk_crossborder.lua", "r")
  if f then f:close(); return true end
  return false
end

-- PassWall reaches its pages and our mirrored action endpoints through the same
-- helper. Only the pages move; every action endpoint stays where it is
-- registered, so anything not listed here keeps the PassWall path.
local function moved_page(name)
  if not tk_pages() then return nil end
  if name == "" or name == "node_list" or name == "nodes" then return "nodes" end
  if name == "node_config" or name == "socks_import" then return name end
  return nil
end

-- Where the operator's action endpoints live. Everything below
-- admin/services/passwall needs the PassWall ACL group, which the customer
-- account deliberately does not have - and must not have, because that group
-- would also put PassWall's own pages back in its menu. So on the TK firmware
-- the same actions are registered a second time under admin/phone/do and every
-- URL helper points there; a plain Kwrt install keeps the PassWall paths.
function action_url(...)
  local args = { ... }
  if tk_pages() then
    return require("luci.dispatcher").build_url("admin", "phone", "do", unpack(args))
  end
  if not args[1] or args[1] == "" or args[1] == "node_list" or args[1] == "nodes" then
    args[1] = "smart_nodes"
  elseif args[1] == "node_config" then
    args[1] = "smart_node_config"
  else
    args[1] = "smart_" .. args[1]
  end
  return require("luci.dispatcher").build_url("admin", "services", "passwall", unpack(args))
end

local function smart_url(...)
  local args = { ... }
  local moved = moved_page(args[1] or "")
  if moved then
    args[1] = moved
    return require("luci.dispatcher").build_url("admin", "phone", "pages", unpack(args))
  end
  return action_url(...)
end

local function page_url(name)
  local moved = moved_page(name)
  if moved then
    return require("luci.dispatcher").build_url("admin", "phone", "pages", moved)
  end
  return action_url(name)
end

local function call_passwall(name)
  local api = require "luci.passwall.api"
  local controller = require "luci.controller.passwall"
  local original_url = api.url
  api.url = smart_url
  local result = { pcall(controller[name]) }
  api.url = original_url
  if not result[1] then error(result[2]) end
  return unpack(result, 2)
end

local function mirror(name)
  return function() return call_passwall(name) end
end

-- What a binding really points at. A binding stores the node's SECTION NAME,
-- and an anonymous section's generated name is derived from its position: the
-- moment any section is deleted, every later anonymous section is renumbered
-- and the stored names silently point at their neighbours - the bindings stay
-- "valid" (a section with that name exists) while meaning a different node.
-- So before deleting anything, remember each binding's node by (address,
-- remarks), and afterwards walk the bindings back onto the node that carries
-- the same identity. This covers both a truly deleted node (nothing carries
-- the identity any more; the reference is cleared) and a shifted one.
local function node_identity(id)
  if not id or id == "" then return nil end
  local cursor = uci.cursor()
  if not cursor:get("passwall", id) then return nil end
  local addr = cursor:get("passwall", id, "address")
  local remark = cursor:get("passwall", id, "remarks")
  if addr == nil and remark == nil then return nil end
  return { addr = addr or "", remark = remark or "" }
end

local function snapshot_node_refs()
  local cursor = uci.cursor()
  local snap = { bindings = {}, relay = nil }
  cursor:foreach("passwall_smart", "binding", function(binding)
    local id = node_identity(binding.node)
    if id then snap.bindings[binding[".name"]] = id end
  end)
  snap.relay = node_identity(cursor:get("passwall_smart", "relay", "preproxy_node"))
  return snap
end

local function find_node_by_identity(want)
  local cursor, found, loose = uci.cursor(), nil, nil
  cursor:foreach("passwall", "nodes", function(node)
    if (node.address or "") == want.addr then
      if (node.remarks or "") == want.remark then
        found = node[".name"]
        return false
      end
      if not loose then loose = node[".name"] end
    end
  end)
  return found or loose
end

local function reconcile_deleted_nodes(snap)
  local cursor, changed = uci.cursor(), false
  local function points_at(id, want)
    if not id or id == "" then return false end
    return (cursor:get("passwall", id, "address") or "") == want.addr
       and (cursor:get("passwall", id, "remarks") or "") == want.remark
  end
  cursor:foreach("passwall_smart", "binding", function(binding)
    local want = snap and snap.bindings[binding[".name"]]
    local id = binding.node
    if want then
      if not points_at(id, want) then
        local fixed = find_node_by_identity(want)
        if fixed then
          cursor:set("passwall_smart", binding[".name"], "node", fixed)
        else
          cursor:delete("passwall_smart", binding[".name"], "node")
        end
        changed = true
      end
    elseif id and id ~= "" and not cursor:get("passwall", id) then
      cursor:delete("passwall_smart", binding[".name"], "node")
      changed = true
    end
  end)
  local pre = cursor:get("passwall_smart", "relay", "preproxy_node")
  if snap and snap.relay then
    if not points_at(pre, snap.relay) then
      local fixed = find_node_by_identity(snap.relay)
      if fixed then
        cursor:set("passwall_smart", "relay", "preproxy_node", fixed)
      else
        cursor:delete("passwall_smart", "relay", "preproxy_node")
        cursor:set("passwall_smart", "relay", "enabled", "0")
      end
      changed = true
    end
  elseif pre and pre ~= "" and not cursor:get("passwall", pre) then
    cursor:delete("passwall_smart", "relay", "preproxy_node")
    cursor:set("passwall_smart", "relay", "enabled", "0")
    changed = true
  end
  if changed then cursor:commit("passwall_smart") end
  require("luci.passwall.api").sys.call("/usr/libexec/passwall-smart/wifi-killswitch >/tmp/passwall-smart-wifi-killswitch.log 2>&1; ( /usr/libexec/passwall-smart/queue-apply ) >/tmp/passwall-smart-incremental-ui.log 2>&1 &")
end

local mirrored_actions = {
  "add_node", "copy_node", "clear_all_nodes", "delete_select_nodes",
  "get_now_use_node", "urltest_node", "ping_node", "link_add_node",
  "reassign_group", "set_node", "get_node", "save_node_list_opt",
  "fetch_certsha256", "gen_client_config", "update_config"
}

-- Deleting has to be done here rather than by calling PassWall's handler: that
-- one only stages the change (uci_save) and redirects, and the staged delta
-- lives in this uwsgi worker's libuci state. The node disappears from the list
-- and comes back on the next reload, while nothing is ever written to
-- /etc/config - the page lies about what happened. Commit, then let the config
-- trigger rebuild the proxy.
local function remove_nodes(ids)
  local cursor = uci.cursor()
  local snap = snapshot_node_refs()
  local removed = 0
  for id in (tostring(ids or "")):gmatch("[^,%s]+") do
    if id:match("^[A-Za-z0-9_]+$") and cursor:get("passwall", id) then
      if cursor:get("passwall", "@global[0]", "node") == id then
        cursor:delete("passwall", "@global[0]", "node")
      end
      cursor:delete("passwall", id)
      removed = removed + 1
    end
  end
  if removed > 0 then
    cursor:commit("passwall")
    reconcile_deleted_nodes(snap)
  end
  return removed
end

function delete_select_nodes()
  remove_nodes(http.formvalue("ids"))
  http.redirect(page_url("nodes"))
end

function clear_all_nodes()
  local cursor, ids = uci.cursor(), {}
  cursor:foreach("passwall", "nodes", function(node)
    -- The shipped shunt node is the router's own; clearing "all nodes" is about
    -- the imported ones.
    if node[".name"] == "simpleshunt" and node.protocol == "_shunt" then return end
    if node[".name"] ~= "myshunt" then ids[#ids + 1] = node[".name"] end
  end)
  remove_nodes(table.concat(ids, ","))
  http.redirect(page_url("nodes"))
end

for _, name in ipairs(mirrored_actions) do
  if name == "clear_all_nodes" or name == "delete_select_nodes" then
    _M["smart_" .. name] = _M[name]
  else
    _M["smart_" .. name] = mirror(name)
  end
end

local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
local b64alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local function b64decode(input)
  local clean = (input or ""):gsub("%s+", ""):gsub("-", "+"):gsub("_", "/")
  local rem = #clean % 4
  if clean == "" or rem == 1 then return nil end
  if rem == 2 then clean = clean .. "==" elseif rem == 3 then clean = clean .. "=" end
  local payload, padding = clean:match("^([A-Za-z0-9+/]*)(=*)$")
  if not payload or #padding > 2 then return nil end
  local body, out, value, bits = clean:gsub("=", ""), {}, 0, 0
  for i = 1, #body do
    local pos = b64alphabet:find(body:sub(i, i), 1, true)
    if not pos then return nil end
    value, bits = value * 64 + pos - 1, bits + 6
    while bits >= 8 do
      bits = bits - 8
      out[#out + 1] = string.char(math.floor(value / (2 ^ bits)) % 256)
      value = value % (2 ^ bits)
    end
  end
  return table.concat(out)
end

-- Vendors label their proxy lists loosely: endpoints published as socks://
-- regularly turn out to speak HTTP and answer a SOCKS greeting with
-- "HTTP/1.1 407", which xray reports as "unexpected server version: 72".
-- Both schemes are accepted here so each endpoint can be stored under the
-- protocol it actually speaks.
local function scheme_to_kind(scheme)
  scheme = scheme:lower()
  if scheme == "socks" or scheme == "socks5" then return "socks" end
  if scheme == "http" or scheme == "https" then return "http" end
  return nil
end

local function parse_socks(line)
  line = trim(line)
  -- Accept links copied with a Markdown escape before the scheme colon.
  line = line:gsub("^(%a[%w+.-]*)\\://", "%1://")
  if line == "" or line:sub(1, 1) == "#" then return nil end
  local scheme, body = line:match("^(%a[%w+.-]*)://(.*)$")
  if not body then return nil, "不是 socks:// 或 http:// 链接" end
  local kind = scheme_to_kind(scheme)
  if not kind then return nil, "不支持的协议：" .. tostring(scheme) end
  local auth, remark = body:match("^(.-)#(.*)$")
  auth, remark = auth or body, http.urldecode(remark or "")
  local userpass, hostport = auth:match("^(.-)@(.+)$")
  hostport = hostport or auth
  local username, password = "", ""
  if userpass then
    local user, pass = userpass:match("^([^:]*):(.*)$")
    if user then
      username, password = http.urldecode(user), http.urldecode(pass)
    else
      local credentials = b64decode(userpass)
      if not credentials then return nil, "Base64 用户名密码解析失败" end
      username, password = credentials:match("^([^:]*):(.*)$")
      if not username then return nil, "Base64 内容不是 用户名:密码" end
    end
  end
  local address, port = hostport:match("^%[([^%]]+)%]:(%d+)$")
  if not address then address, port = hostport:match("^([^:]+):(%d+)$") end
  if not address or not port or tonumber(port) < 1 or tonumber(port) > 65535 then
    return nil, "地址或端口无效"
  end
  return { address = http.urldecode(address), port = port, username = username,
           password = password, remarks = remark, kind = kind }
end

function socks_import()
  luci.template.render("passwall_smart/socks_import")
end

local function vue_node_session()
  local dispatcher = require "luci.dispatcher"
  local sid = dispatcher.context and dispatcher.context.authsession
  local token = dispatcher.context and dispatcher.context.authtoken
  if http.getenv("REQUEST_METHOD") ~= "POST" or not sid or not token
     or token ~= http.formvalue("token") then return nil end
  local access = util.ubus("session", "access", {
    ubus_rpc_session=sid, scope="uci", object="passwall", ["function"]="write"
  })
  return access and access.access and sid or nil
end

local function vue_node_reply(code, value, lock)
  if lock then lock:close() end
  http.status(code, code == 200 and "OK" or "Node request rejected")
  http.header("Cache-Control", "no-store")
  http.prepare_content("application/json")
  http.write(require("luci.jsonc").stringify(value))
end

local function vue_node_lock()
  local lock = require("nixio").open("/var/lock/tk-vue-nodes.lock", "w", "600")
  if lock and lock:lock("tlock") then return lock end
  if lock then lock:close() end
end

local function node_ids()
  local result = util.ubus("uci", "get", {config="passwall", type="nodes"})
  return result and result.values
end

-- Older PassWall reads manual imports from a fixed file and returns no JSON.
-- Serialize this path with the node editor and verify the committed sections.
local function legacy_link_import(chunk, group)
  local before = node_ids()
  if not before then return 0, "读取节点列表失败" end
  local nixio = require "nixio"
  local path = "/tmp/links.conf"
  local file = nixio.open(path, nixio.open_flags("wronly", "creat", "excl"), "600")
  if not file then return 0, "导入文件正在使用，请稍后再试" end
  local ok, status = pcall(function()
    local offset = 0
    while offset < #chunk do
      local written = file:write(chunk, offset)
      if not written or written <= 0 then return 1 end
      offset = offset + written
    end
    file:close()
    file = nil
    return require("luci.sys").call("lua /usr/share/passwall/subscribe.lua add " ..
      util.shellquote(group) .. " >/dev/null 2>&1")
  end)
  if file then file:close() end
  os.remove(path)
  local after = node_ids()
  if not after then return 0, "请刷新列表核对导入结果" end
  local added = 0
  for id in pairs(after) do
    if not before[id] then added = added + 1 end
  end
  if added > 0 then return added end
  if not ok or status ~= 0 then return 0, "节点解析程序执行失败" end
  return 0, "未新增节点，请检查分享链接和协议"
end

function smart_quick_setup()
  local sid = vue_node_session()
  local chunk = http.formvalue("chunk") or ""
  local message
  if not sid then
    message = "Session expired. Refresh the node list."
  elseif http.formvalue("chunk_index") ~= "0" or http.formvalue("total_chunks") ~= "1" or #chunk > 131072 or chunk == "" then
    message = "Invalid node import request"
  else
    local supported = { vless=true, vmess=true, ss=true, ssr=true, trojan=true, hysteria2=true, hy2=true, tuic=true, anytls=true }
    for line in chunk:gmatch("[^\r\n]+") do
      local protocol = line:match("^%s*([%w]+)://")
      if not protocol or not supported[protocol:lower()] then
        message = "Paste individual node share links. Subscription URLs are disabled."
        break
      end
    end
  end
  local function reply(count, reason)
    return vue_node_reply(200, {code=count > 0 and 1 or 0, data={count=count, message=reason}})
  end
  if message then return reply(0, message) end
  local group = http.formvalue("group") or "default"
  if group == "" then group = "default" end
  if #group > 128 or group:find("[%c]") then return reply(0, "分组名称无效") end
  if type(require("luci.controller.passwall").quick_setup) == "function" then
    return call_passwall("quick_setup")
  end
  local lock = vue_node_lock()
  if not lock then return reply(0, "正在修改节点，请稍后重试") end
  local cursor = uci.cursor()
  cursor:set_session_id(sid)
  local pending = cursor:changes("passwall")
  if type(pending) ~= "table" or next(pending) then
    lock:close()
    return reply(0, "请先保存并应用节点改动")
  end
  local ok, count, reason = pcall(legacy_link_import, chunk, group)
  lock:close()
  if not ok then return reply(0, "导入失败，请刷新列表核对结果") end
  return reply(count, reason)
end

local xray_advanced = {
  tls="flag", reality="flag", utls="flag", tls_serverName="host",
  transport="transport", fingerprint="fingerprint", alpn="alpn",
  ws_host="text", ws_path="text", grpc_serviceName="text",
  httpupgrade_host="text", httpupgrade_path="text", xhttp_host="text", xhttp_path="text",
  reality_publicKey="public_key", reality_shortId="short_id", reality_spiderX="text",
}
local advanced_options = {
  transport={raw=true,tcp=true,mkcp=true,ws=true,grpc=true,httpupgrade=true,xhttp=true},
  fingerprint={chrome=true,firefox=true,edge=true,safari=true,["360"]=true,qq=true,
    ios=true,android=true,random=true,randomized=true,unsafe=true},
  alpn={default=true,h3=true,h2=true,["h3,h2"]=true,["http/1.1"]=true,
    ["h2,http/1.1"]=true,["h3,h2,http/1.1"]=true},
}
local function safe_advanced(kind,value)
  if type(value)~="string" or #value>1024 or value:find("%c") then return false end
  if kind=="flag" then return value=="0" or value=="1" end
  if value=="" then return true end
  if advanced_options[kind] then return advanced_options[kind][value] == true end
  if kind=="host" then return #value<=253 and value:match("^[%w%.:%-]+$") ~= nil end
  if kind=="short_id" then return #value<=16 and #value%2==0 and value:match("^%x+$")~=nil end
  if kind=="public_key" then return #value<=128 and value:match("^[%w_%-+/=]+$")~=nil end
  return true
end

function vue_node_edit()
  local sid = vue_node_session()
  if not sid then return vue_node_reply(403, {ok=false, error="session"}) end
  local id = http.formvalue("id")
  local op = http.formvalue("op")
  local expected = http.formvalue("expected")
  local name = http.formvalue("name")
  if type(id) ~= "string" or #id > 128 or not id:match("^[%w_%-]+$")
     or type(expected) ~= "string" or #expected > 1024 or (op ~= "rename" and op ~= "delete" and op ~= "details" and op ~= "update_endpoint")
     or (op == "rename" and (type(name) ~= "string" or #name > 255 or name:find("%c") or trim(name)=="")) then
    return vue_node_reply(400, {ok=false, error="input"})
  end

  local lock = vue_node_lock()
  if not lock then return vue_node_reply(409, {ok=false, error="busy"}) end
  local function reply(code, value) return vue_node_reply(code, value, lock) end
  local cursor = uci.cursor()
  cursor:set_session_id(sid)
  local pending = cursor:changes("passwall")
  if type(pending) ~= "table" or next(pending) then return reply(409, {ok=false, error="pending"}) end
  local node = cursor:get_all("passwall", id)
  if not node or node[".type"] ~= "nodes" then return reply(404, {ok=false, error="missing"}) end
  local current = trim(node.remarks or "")
  if (current ~= "" and current or id) ~= expected then return reply(409, {ok=false, error="stale"}) end

  local protocol = node.type == "Socks" and "socks" or node.protocol
  local with_password = {socks=true,http=true,trojan=true,ss=true,ssr=true,hysteria2=true,tuic=true,anytls=true}
  local with_id = {vless=true,vmess=true,tuic=true}
  local editable = with_password[protocol] or with_id[protocol]
  local old_host, old_port = node.address or "", tostring(node.port or "")
  if op == "details" or op == "update_endpoint" then
    if not editable then return reply(400, {ok=false,error="unsupported"}) end
    if op == "details" then
      local advanced
      if node.type=="Xray" then
        advanced={}
        for key in pairs(xray_advanced) do advanced[key]=node[key] or "" end
      end
      return reply(200, {ok=true, details={
        address=old_host, port=old_port, protocol=protocol, advanced=advanced,
        userEditable=(protocol=="socks" or protocol=="http"),
        passwordEditable=not not with_password[protocol], uuidEditable=not not with_id[protocol],
      }})
    end
  end

  local saved
  if op == "update_endpoint" then
    if http.formvalue("old_address") ~= old_host or http.formvalue("old_port") ~= old_port
       or http.formvalue("protocol") ~= protocol then return reply(409,{ok=false,error="stale"}) end
    local host, port = http.formvalue("address"), http.formvalue("port")
    local number = type(port) == "string" and port:match("^%d+$") and tonumber(port)
    if type(host) ~= "string" or #host > 253 or host == "" or not host:match("^[%w%.:%-]+$")
       or not number or number < 1 or number > 65535 then return reply(400,{ok=false,error="endpoint"}) end
    local fields = {address=host, port=tostring(number)}
    for key,kind in pairs(xray_advanced) do
      local value = http.formvalue("advanced_"..key)
      if value ~= nil then
        if node.type~="Xray" or not safe_advanced(kind,value) then return reply(400,{ok=false,error="advanced"}) end
        if http.formvalue("old_advanced_"..key) ~= (node[key] or "") then
          return reply(409,{ok=false,error="stale"})
        end
        fields[key]=value
      end
    end
    local tls, reality = fields.tls or node.tls, fields.reality or node.reality
    if (fields.tls or fields.reality or fields.reality_publicKey)
       and reality=="1" and (tls~="1" or (fields.reality_publicKey or node.reality_publicKey or "")=="") then
      return reply(400,{ok=false,error="advanced"})
    end
    local change_user = http.formvalue("change_username") == "1"
    local change_password = http.formvalue("change_password") == "1"
    local change_uuid = http.formvalue("change_uuid") == "1"
    if change_user then
      local username = http.formvalue("username")
      if (protocol ~= "socks" and protocol ~= "http") or type(username) ~= "string"
         or #username > 255 or username:find("%c") then return reply(400,{ok=false,error="credential"}) end
      fields.username = username
    end
    if change_password then
      local password = http.formvalue("password")
      if not with_password[protocol] or type(password) ~= "string" or #password > 4096
         or password:find("%c") or (password=="" and protocol~="socks" and protocol~="http") then
        return reply(400,{ok=false,error="credential"})
      end
      fields.password = password
    end
    if change_uuid then
      local uuid = http.formvalue("uuid")
      if not with_id[protocol] or type(uuid) ~= "string" or #uuid ~= 36
         or not uuid:match("^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$") then
        return reply(400,{ok=false,error="credential"})
      end
      fields.uuid = uuid
    end
    saved = true
    for field,value in pairs(fields) do
      if not cursor:set("passwall", id, field, value) then saved=false; break end
    end
  elseif op == "rename" then
    saved = cursor:set("passwall", id, "remarks", trim(name))
  else
    if node[".anonymous"] ~= false then return reply(409, {ok=false, error="anonymous"}) end
    local referenced = false
    local function inspect(row)
      for key,value in pairs(row) do
        if type(key) == "string" and key:sub(1,1) ~= "." then
          if value == id then referenced=true; return false end
          if type(value) == "table" then
            for _,entry in pairs(value) do
              if entry == id then referenced=true; return false end
            end
          end
        end
      end
    end
    local bindings = cursor:foreach("passwall_smart", nil, inspect)
    local config = cursor:foreach("passwall", nil, function(row)
      if row[".name"] ~= id then return inspect(row) end
    end)
    if not bindings or not config then return reply(503, {ok=false, error="check"}) end
    if referenced then return reply(409, {ok=false, error="referenced"}) end
    saved = cursor:delete("passwall", id)
  end
  if not saved or not cursor:commit("passwall") then
    cursor:revert("passwall")
    return reply(503, {ok=false, error="commit"})
  end
  return reply(200, {ok=true})
end

function vue_socks_import()
  local sid = vue_node_session()
  if not sid then return vue_node_reply(403, {ok=false, error="session"}) end
  local lock
  local function reply(code, value) return vue_node_reply(code, value, lock) end
  local raw = http.formvalue("links") or ""
  if raw == "" or #raw > 131072 then return reply(400, {ok=false, error="size"}) end
  local items, number = {}, 0
  for line in raw:gmatch("[^\r\n]+") do
    number = number + 1
    local item, err = parse_socks(line)
    if err or (item and (item.kind ~= "socks" or item.address:find("[%s/%c]")
       or item.username:find("%c") or item.password:find("%c") or item.remarks:find("%c"))) then
      return reply(400, {ok=false, error="link", line=number})
    end
    if item then
      if #items >= 256 then return reply(400, {ok=false, error="size"}) end
      if item.remarks == "" then item.remarks=string.format("SOCKS-%03d", number) end
      items[#items+1] = item
    end
  end
  if #items == 0 then return reply(400, {ok=false, error="empty"}) end

  lock = vue_node_lock()
  if not lock then
    return reply(409, {ok=false, error="busy"})
  end
  local cursor = uci.cursor()
  cursor:set_session_id(sid)
  local pending = cursor:changes("passwall")
  if type(pending) ~= "table" or next(pending) then
    return reply(409, {ok=false, error="pending"})
  end
  local fs = require "nixio.fs"
  local ids = {}
  for _,item in ipairs(items) do
    local uuid = (fs.readfile("/proc/sys/kernel/random/uuid") or ""):match("^[%x%-]+")
    local id = uuid and ("tknode" .. uuid:gsub("-", ""))
    local fields = {
      passwall_smart="1", type="Socks", remarks=item.remarks,
      address=item.address, port=item.port, username=item.username, password=item.password,
    }
    local saved = id and not cursor:get("passwall", id) and cursor:set("passwall", id, "nodes")
    if saved then
      for field,value in pairs(fields) do
        if not cursor:set("passwall", id, field, value) then saved=false; break end
      end
    end
    if not saved then
      cursor:revert("passwall")
      return reply(503, {ok=false, error="write"})
    end
    ids[#ids+1] = id
  end
  if not cursor:commit("passwall") then
    cursor:revert("passwall")
    return reply(503, {ok=false, error="commit"})
  end
  return reply(200, {ok=true, count=#ids, ids=ids})
end

function socks_import_run()
  if http.getenv("REQUEST_METHOD") ~= "POST" then
    http.redirect(page_url("socks_import"))
    return
  end
  local raw = http.formvalue("links") or ""
  local cursor, ok, bad, number = uci.cursor(), {}, {}, 0
  for line in raw:gmatch("[^\r\n]+") do
    number = number + 1
    local item, err = parse_socks(line)
    if item then
      if item.remarks == "" then
        item.remarks = string.format("%s-%03d", item.kind == "http" and "HTTP" or "SOCKS", number)
      end
      -- A named section keeps its name for life. Anonymous ones are renumbered
      -- whenever any section is deleted, which silently re-points every binding
      -- that stored the name at a neighbouring node (see reconcile_deleted_nodes).
      local id, n = nil, 1
      while not id do
        local candidate = "tknode" .. tostring(n)
        if not cursor:get("passwall", candidate) then id = candidate end
        n = n + 1
      end
      cursor:set("passwall", id, "nodes")
      cursor:set("passwall", id, "passwall_smart", "1")
      if item.kind == "http" then
        -- xray carries HTTP proxies as an Xray node with protocol http; the
        -- credentials ride along in the outbound's users block.
        cursor:set("passwall", id, "type", "Xray")
        cursor:set("passwall", id, "protocol", "http")
      else
        cursor:set("passwall", id, "type", "Socks")
      end
      cursor:set("passwall", id, "remarks", item.remarks)
      cursor:set("passwall", id, "address", item.address)
      cursor:set("passwall", id, "port", item.port)
      cursor:set("passwall", id, "username", item.username)
      cursor:set("passwall", id, "password", item.password)
      ok[#ok + 1] = require("luci.xml").pcdata(item.remarks .. "（" .. (item.kind == "http" and "HTTP" or "SOCKS5") .. "）")
    elseif err then
      bad[#bad + 1] = string.format("第%d行：%s", number, require("luci.xml").pcdata(err))
    end
  end
  if #ok > 0 then cursor:commit("passwall") end
  local out = (#ok > 0 and ("<strong>已导入：</strong>" .. table.concat(ok, "、")) or "") ..
              (#bad > 0 and ("<br /><strong>未导入：</strong>" .. table.concat(bad, "<br />")) or "")
  local f = io.open("/tmp/passwall-smart-socks-import.result", "w")
  if f then f:write(out); f:close() end
  if http.formvalue("return_to_nodes") == "1" then
    http.redirect(page_url("nodes") .. "?socks_result=1")
    return
  end
  http.redirect(page_url("socks_import"))
end

function nodes()
  local cursor, list = uci.cursor(), {}
  cursor:foreach("passwall", "nodes", function(node)
    if node.passwall_smart == "1" then
      list[#list + 1] = { id = node[".name"], remarks = node.remarks or node[".name"], address = node.address or "", port = node.port or "", username = node.username or "" }
    end
  end)
  table.sort(list, function(a, b) return a.remarks < b.remarks end)
  luci.template.render("passwall_smart/nodes", { nodes = list })
end

function node_delete()
  if http.getenv("REQUEST_METHOD") == "POST" then
    local id = http.formvalue("id")
    if id and id:match("^[A-Za-z0-9_]+$") then
      local cursor, node = uci.cursor(), uci.cursor():get_all("passwall", id)
      if node and node.passwall_smart == "1" then
        cursor:delete("passwall", id)
        cursor:commit("passwall")
        reconcile_deleted_nodes()
      end
    end
  end
  http.redirect(page_url("nodes"))
end

function index()
  if not nixio.fs.access("/etc/config/passwall") then return end
  local function protect(e)
    e.acl_depends = { "tk-crossborder" }
    return e
  end
  -- On the TK firmware the application owns the navigation and links here from
  -- its own group, so these two must not also appear as menu entries. Telling
  -- them apart by the TK controller's presence is deliberate: clearing the title
  -- from another controller would depend on load order, which is not guaranteed.
  local function menu_title(text)
    local tk = io.open("/usr/lib/lua/luci/controller/tk_crossborder.lua", "r")
    if tk then
      tk:close()
      return nil
    end
    return text
  end
  protect(entry({"admin", "services", "passwall_smart"}, alias("admin", "services", "passwall", "smart_bindings"), nil)).dependent = false
  protect(entry({"admin", "services", "passwall", "smart_bindings"}, cbi("passwall_smart/bindings"), menu_title(_("设备绑定")), 10)).dependent = false
  protect(entry({"admin", "services", "passwall", "smart_nodes"}, cbi("passwall_smart/node_list"), menu_title(_("节点管理")), 20)).dependent = false
  protect(entry({"admin", "services", "passwall", "smart_node_config"}, cbi("passwall_smart/node_config"))).leaf = true
  for _, name in ipairs(mirrored_actions) do
    protect(entry({"admin", "services", "passwall", "smart_" .. name}, call("smart_" .. name))).leaf = true
  end
  protect(entry({"admin", "services", "passwall", "smart_node_delete"}, call("node_delete"))).leaf = true
  protect(entry({"admin", "services", "passwall", "smart_socks_import"}, call("socks_import"))).leaf = true
  protect(entry({"admin", "services", "passwall", "smart_socks_import_run"}, call("socks_import_run"))).leaf = true

  -- The operator's node list calls PassWall's own actions by URL: load the list,
  -- ping a node, copy it, delete it. Every one of them used to live only under
  -- admin/services/passwall, which needs the PassWall ACL group - the customer
  -- account has it neither by policy nor by accident, so for that account the
  -- list came up empty and every button did nothing. Publishing the same actions
  -- under the TK path puts them behind the ACL the operator does have.
  --
  -- Registered here rather than from the TK controller on purpose: this
  -- dispatcher resolves a call target as a bare function name inside the
  -- controller that registered the route, so a route registered elsewhere could
  -- not reach these functions ("Cannot resolve function").
  if tk_pages() then
    local actions = entry({"admin", "phone", "do"}, nil, nil, 99)
    actions.dependent = false
    actions.acl_depends = { "tk-crossborder" }
    for order, name in ipairs({
      "get_node", "ping_node", "urltest_node", "get_now_use_node", "add_node",
      "copy_node", "link_add_node", "set_node", "reassign_group",
      "save_node_list_opt", "delete_select_nodes", "clear_all_nodes",
      "fetch_certsha256", "gen_client_config", "update_config",
      "socks_import_run", "node_delete", "quick_setup", "vue_socks_import", "vue_node_edit",
    }) do
      local target = (name == "socks_import_run" or name == "node_delete" or name == "vue_socks_import" or name == "vue_node_edit")
                     and name or ("smart_" .. name)
      local leaf = entry({"admin", "phone", "do", name}, call(target), nil, order)
      leaf.dependent = false
      leaf.acl_depends = { "tk-crossborder" }
      leaf.leaf = true
    end
  end
end
