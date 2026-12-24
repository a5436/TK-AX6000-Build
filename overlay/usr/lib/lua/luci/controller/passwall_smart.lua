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

function smart_quick_setup()
  local _, session = require("luci.dispatcher").is_authenticated({
    methods = { "cookie:sysauth_https", "cookie:sysauth_http" }
  })
  local token = http.formvalue("token")
  local chunk = http.formvalue("chunk") or ""
  local message
  if http.getenv("REQUEST_METHOD") ~= "POST" or not session or not session.token or token ~= session.token then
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
  if message then
    http.prepare_content("application/json")
    http.write_json({ code=0, data={ message=message } })
    return
  end
  return call_passwall("quick_setup")
end

function socks_import()
  luci.template.render("passwall_smart/socks_import")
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
      "socks_import_run", "node_delete", "quick_setup",
    }) do
      local target = (name == "socks_import_run" or name == "node_delete")
                     and name or ("smart_" .. name)
      local leaf = entry({"admin", "phone", "do", name}, call(target), nil, order)
      leaf.dependent = false
      leaf.acl_depends = { "tk-crossborder" }
      leaf.leaf = true
    end
  end
end
