local uci = require "luci.model.uci".cursor()
local json = require "luci.jsonc"
local xray = require "luci.passwall.util_xray"

local mode = arg[1] or "shadow"
assert(mode == "shadow" or mode == "apply" or mode == "rollback" or mode == "check" or mode == "dhcp",
  "mode: shadow|apply|rollback|check|dhcp")

local root = "/etc/passwall-smart/incremental"
local state = "/var/run/passwall-smart-incremental"
os.execute("mkdir -p " .. root .. " " .. state .. " /var/run/passwall-smart-probe")

local function shquote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function readcmd(cmd)
  local p = io.popen(cmd)
  local s = p and p:read("*l") or nil
  if p then p:close() end
  return s
end

local function readfile(path)
  local f = assert(io.open(path, "r")); local s = f:read("*a"); f:close(); return s
end

local function writefile(path, data)
  local f = assert(io.open(path, "w"))
  assert(f:write(data)); assert(f:close())
end
local function optional(path)
  local f = io.open(path, "r")
  if not f then return "" end
  local text = f:read("*a"); f:close()
  return text or ""
end
local function replace(path, data)
  if optional(path) == data and data ~= "" then return end
  writefile(path .. ".tmp", data)
  assert(os.rename(path .. ".tmp", path))
end
local function uptime()
  return math.floor(tonumber(optional("/proc/uptime"):match("^[%d.]+")) or 0)
end

local function core_owned(i, pid)
  return pid and pid:match("^%d+$") and tonumber(pid) > 1
    and os.execute("/usr/libexec/passwall-smart/slot-health --owner " .. i .. " " .. pid .. " >/dev/null 2>&1") == 0
end

local function stop_core(i, pid)
  if pid and pid:match("^%d+$") then
    local rc = os.execute("/usr/libexec/passwall-smart/tk-deployment-budget slot-stop " .. i .. " " .. pid .. " 2>/dev/null")
    if rc ~= 0 then io.stderr:write("Cannot stop managed Xray slot " .. i .. "\n") end
  end
end

local function candidate_alive(i, pid, port)
  return pid and pid:match("^%d+$") and tonumber(pid) > 1 and port
    and os.execute("/usr/libexec/passwall-smart/slot-health --candidate " .. i .. " " .. pid .. " " .. port .. " >/dev/null 2>&1") == 0
end

-- Used when PassWall has not produced an ACL config and no previous binding
-- config has been saved: without this the very first apply on a freshly
-- flashed router has nothing to start from and aborts. Every inbound a binding
-- needs is here, including the DNS one, because the deploy asserts on it.
local function builtin_base()
  return {
    log = { loglevel = "warning" },
    -- Answers the queries the devices send to dns-in, so they are resolved by
    -- the node instead of by the router's own resolver.
    dns = { servers = { "tcp://8.8.8.8", "tcp://8.8.4.4" }, queryStrategy = "UseIPv4" },
    inbounds = {
      { tag = "tcp_redir", port = 11201, protocol = "tunnel",
        streamSettings = { sockopt = { tproxy = "redirect" } },
        settings = { followRedirect = true, allowedNetwork = "tcp" } },
      { tag = "udp_redir", port = 11201, protocol = "tunnel",
        streamSettings = { sockopt = { tproxy = "tproxy" } },
        settings = { followRedirect = true, allowedNetwork = "udp" } },
      { tag = "dns-in", port = 53, listen = "0.0.0.0", protocol = "dokodemo-door",
        sniffing = { enabled = false },
        settings = { address = "8.8.8.8", port = 53, network = "tcp,udp" } }
    },
    outbounds = {
      { tag = "passwall-smart-target", protocol = "socks", settings = { servers = {} } },
      { tag = "direct", protocol = "freedom" },
      { tag = "blackhole", protocol = "blackhole" },
      { tag = "dns-out", protocol = "dns" }
    },
    routing = { rules = {
      { type = "field", inboundTag = { "dns-in" }, outboundTag = "dns-out" },
      { type = "field", ruleTag = "default", network = "tcp,udp", outboundTag = "passwall-smart-target" }
    } }
  }
end

-- Devices are handed the router's own address as their resolver, so their
-- lookups never traverse prerouting and are answered locally - which is the
-- leak the proxy exists to prevent. nft cannot redirect them (nat chains have
-- no input hook), so the devices are told to resolve against an outside
-- address instead: their queries then leave as forwarded traffic and the
-- existing rules divert them into the per-device proxy.
local function sync_dhcp_dns(devices)
  local want = {}
  for _, v in ipairs(devices) do want[v.mac:lower()] = true end

  local cursor = uci.cursor()
  local changed, present = false, {}

  cursor:foreach("dhcp", "host", function(s)
    if s.tag == "smartbound" then
      if s.mac and want[s.mac:lower()] then
        present[s.mac:lower()] = true
        -- Newer dnsmasq init scripts skip MAC/tag-only host sections.
        if not s.name or s.name == "" then
          assert(cursor:set("dhcp", s[".name"], "name", "tk-" .. s.mac:lower():gsub(":", "")))
          changed = true
        end
        if s.broadcast ~= "1" then
          assert(cursor:set("dhcp", s[".name"], "broadcast", "1"))
          changed = true
        end
      else
        assert(cursor:delete("dhcp", s[".name"]))
        changed = true
      end
    end
  end)

  for mac in pairs(want) do
    if not present[mac] then
      local sid = assert(cursor:add("dhcp", "host"))
      assert(cursor:set("dhcp", sid, "mac", mac))
      assert(cursor:set("dhcp", sid, "name", "tk-" .. mac:gsub(":", "")))
      assert(cursor:set("dhcp", sid, "tag", "smartbound"))
      assert(cursor:set("dhcp", sid, "broadcast", "1"))
      changed = true
    end
  end

  local tag = cursor:get_all("dhcp", "smartbound")
  if not tag or tag.dhcp_option ~= "6,8.8.8.8" then
    if not tag then assert(cursor:set("dhcp", "smartbound", "tag")) end
    assert(cursor:set("dhcp", "smartbound", "dhcp_option", "6,8.8.8.8"))
    changed = true
  end

  local pending = state .. "/dhcp.pending"
  local previous = io.open(pending, "r")
  if previous then previous:close() end
  if changed or previous then
    writefile(pending, "pending\n")
    if changed then assert(cursor:commit("dhcp"), "cannot save DHCP settings") end
    assert(os.execute("/etc/init.d/dnsmasq reload >/dev/null 2>&1") == 0, "dnsmasq reload failed")
    assert(os.remove(pending))
    print("bound devices now resolve through the proxy path")
  end
end

-- One slot per device. A row may name two MACs (mac and mac2) that share its
-- node, and each MAC is proxied, blocked, counted and health-checked on its own,
-- so filling either field alone is a working binding.
local bindings, bound, slot_count = {}, {}, 0
local broken = {}
local function valid_mac(mac)
  return mac and mac:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") and true or false
end
uci:foreach("passwall_smart", "binding", function(s)
  for _, mac in ipairs({ s.mac or "", s.mac2 or "" }) do
    if valid_mac(mac) then
      slot_count = slot_count + 1
      -- Every bound device, including the ones whose node is missing: all of
      -- them are fail-closed, so all of them are kept away from the router's
      -- resolver (see sync_dhcp_dns).
      bound[#bound + 1] = { mac = mac:lower() }
      local node = s.node and s.node ~= "" and uci:get_all("passwall", s.node) or nil
      if node and (node.type == "Xray" or node.type == "Socks") then
        bindings[#bindings + 1] = {
          mac = mac, node = s.node, name = s.name, section = s[".name"], _slot = slot_count,
        }
      else
        io.stderr:write("binding " .. (s[".name"] or "?") .. " has no usable node; Wi-Fi remains blocked\n")
        if s.node and s.node ~= "" then
          broken[#broken + 1] = { row = s[".name"] or "?", node = s.node, mac = mac,
                                  slot = slot_count, name = s.name }
        end
      end
    end
  end
end)

if mode == "dhcp" then
  sync_dhcp_dns(bound)
  return
end

-- Enumerate actual state, including high slots deleted by this edit.
local function cleanup_inactive(keep)
  local slots = {}
  local entries = require("nixio.fs").dir(state)
  if not entries then return end
  for name in entries do
    local id = name:match("^([1-9]%d*)%.%a[%w_]*$")
    if id and not keep[tonumber(id)] then slots[id] = true end
  end
  for id in pairs(slots) do
    local path = state .. "/" .. id .. "."
    for _,kind in ipairs({"health","ok","dns","exit","fault","observe"}) do
      os.remove("/var/run/passwall-smart-probe/"..kind.."-"..id)
    end
    for _,key in ipairs({"pid","newpid"}) do
      local f = io.open(path .. key,"r")
      if f then
        local pid = f:read("*l")
        f:close()
        stop_core(tonumber(id),pid)
      end
    end
    for _,key in ipairs({"pid","newpid","port","node","relay","endpoint","fingerprint","health_port","dns_port","relay_probe"}) do
      os.remove(path .. key)
    end
  end
end

if mode == "rollback" then
  os.execute("nft delete table inet passwall_smart_incremental 2>/dev/null")
  cleanup_inactive({})
  os.remove(state .. "/pending")
  os.remove(state .. "/restarted")
  os.remove(state .. "/ready")
  print("rolled back to native PassWall")
  return
end

local live = {}
local started, active_slots = {}, {}
local restarted = {}
local failed = {}
local relay_sig = (uci:get("passwall_smart", "relay", "enabled") or "0") .. ":" .. (uci:get("passwall_smart", "relay", "preproxy_node") or "")

-- Compare effective outbound settings, not just UCI section IDs. Stable key
-- order avoids false restarts; only hashes, never credentials, enter state.
local function canonical(value)
  if type(value) ~= "table" then return json.stringify(value) end
  local keys, parts = {}, {}
  for key in pairs(value) do keys[#keys + 1] = key end
  table.sort(keys, function(a, b) return type(a) .. tostring(a) < type(b) .. tostring(b) end)
  for _, key in ipairs(keys) do
    parts[#parts + 1] = canonical(key) .. ":" .. canonical(value[key])
  end
  return "{" .. table.concat(parts, ",") .. "}"
end

local function outbound_signature(target, pre)
  if type(target) ~= "table" then return nil end
  local function clean(out)
    local copy = json.parse(json.stringify(out))
    copy.tag, copy._id, copy._flag, copy._flag_proxy_tag = nil, nil, nil, nil
    return copy
  end
  local normalized = clean(target)
  if pre then
    normalized.streamSettings = normalized.streamSettings or {}
    normalized.streamSettings.sockopt = normalized.streamSettings.sockopt or {}
  end
  if normalized.streamSettings and normalized.streamSettings.sockopt then
    normalized.streamSettings.sockopt.dialerProxy = pre and "smart-preproxy" or nil
    if next(normalized.streamSettings.sockopt) == nil then normalized.streamSettings.sockopt = nil end
  end
  if normalized.streamSettings and next(normalized.streamSettings) == nil then normalized.streamSettings = nil end
  local content = canonical({ target = normalized, pre = pre and clean(pre) or false })
  local tmp = readcmd("mktemp /tmp/passwall-smart-fingerprint.XXXXXX")
  if not tmp then return nil end
  local pipe = io.popen("sha256sum > " .. shquote(tmp), "w")
  if not pipe then os.remove(tmp); return nil end
  pipe:write(content); pipe:close()
  local f = io.open(tmp, "r")
  local digest = f and f:read("*l") or ""
  if f then f:close() end
  os.remove(tmp)
  digest = digest:match("^([0-9a-f]+)")
  return digest and #digest == 64 and digest or nil
end

local function health_inbound_tag(slot)
  return "passwall-smart-health-" .. slot
end

local function pin_health_route(rules, slot, target)
  local current = {
    type = "field",
    ruleTag = "passwall-smart-health",
    inboundTag = { health_inbound_tag(slot) },
    outboundTag = target
  }
  local updated = { current }
  for _, rule in ipairs(rules) do
    if rule.ruleTag ~= current.ruleTag and rule.ruleTag~="tk-relay-test" then updated[#updated + 1] = rule end
  end
  return updated
end

local function saved_signature(path, slot)
  local f = io.open(path, "r")
  if not f then return nil end
  local ok, cfg = pcall(json.parse, f:read("*a")); f:close()
  if not ok or type(cfg) ~= "table" then return nil end
  local tag, target, pre
  local rules = (cfg.routing and cfg.routing.rules) or {}
  for _, rule in ipairs(rules) do
    if rule.ruleTag == "default" then tag = rule.outboundTag; break end
  end
  local health = rules[1]
  if not health or health.type ~= "field" or health.ruleTag ~= "passwall-smart-health"
    or health.outboundTag ~= tag or type(health.inboundTag) ~= "table"
    or #health.inboundTag ~= 1 or health.inboundTag[1] ~= health_inbound_tag(slot) then return nil end
  for _, out in ipairs(cfg.outbounds or {}) do if out.tag == tag then target = out; break end end
  if not target then return nil end
  local pre_tag = target.streamSettings and target.streamSettings.sockopt and target.streamSettings.sockopt.dialerProxy
  if pre_tag then
    for _, out in ipairs(cfg.outbounds or {}) do if out.tag == pre_tag then pre = out; break end end
    if not pre then return nil end
    local test=rules[2]
    if not test or test.ruleTag~="tk-relay-test" or test.outboundTag~=pre_tag then return nil end
  end
  return outbound_signature(target, pre)
end

-- Missing node IDs are never recovered by address/port or list position.
-- Both fields of a row must agree on one previously verified target.
local identities, verified = {}, {}
local identity_path = root .. "/verified-targets"
local function load_identities()
  for line in optional(identity_path):gmatch("[^\n]+") do
    local mac, id, hash = line:match("^([%x:]+) ([%w_%-]+) (%x+)$")
    if mac and valid_mac(mac) and #hash == 64 then identities[mac.." "..id] = hash end
  end
end
local function recover_rows()
  local index, rows = {}, {}
  uci:foreach("passwall", "nodes", function(node)
    if node.type ~= "Socks" and node.type ~= "Xray" then return end
    local id = node[".name"]
    local ok,target = pcall(xray.gen_outbound, "passwall-smart-1", uci:get_all("passwall",id), "passwall-smart-target-1")
    local hash = ok and outbound_signature(target,nil)
    if hash then
      if index[hash] == nil then index[hash] = id else index[hash] = false end
    end
  end)
  for _,b in ipairs(broken) do
    local hash = identities[b.mac:lower().." "..b.node]
    local match = hash and index[hash]
    local row = rows[b.row] or {devices={}, match=match}
    rows[b.row] = row
    if not match or row.match ~= match then row.match=false end
    row.devices[#row.devices+1]=b
  end
  local changes, accepted = {}, {}
  for name,row in pairs(rows) do
    local expected = uci:get("passwall_smart",name,"node")
    local unchanged = expected and expected ~= ""
    for _,b in ipairs(row.devices) do
      if b.node ~= expected then unchanged = false; break end
    end
    if row.match and unchanged then
      changes[#changes+1] = {section=name,old=expected,new=row.match}
      accepted[name] = row
    else
      io.stderr:write("No unique verified target for binding " .. name .. "; kept blocked\n")
    end
  end
  if #changes > 0 then
    local payload = assert(json.stringify(changes))
    assert(#payload <= 49152, "binding recovery batch exceeds limit")
    local result = readcmd("printf '%s' " .. shquote(payload) ..
      " | /usr/libexec/passwall-smart/tk-deployment-budget recover-bindings && echo ok")
    assert(result == "ok", "cannot save recovered bindings")
    for name,row in pairs(accepted) do
      for _,b in ipairs(row.devices) do
        bindings[#bindings+1] = {mac=b.mac,node=row.match,name=b.name,section=name,_slot=b.slot}
      end
    end
    -- The lock owner must re-read the committed UCI configuration before
    -- launching any workers or publishing rules for the recovered entries.
    if os.getenv("TK_APPLY_SNAPSHOT") then os.exit(76) end
    table.sort(bindings,function(a,b) return a._slot < b._slot end)
  end
end
if mode=="apply" then
  load_identities()
  if #broken>0 then recover_rows() end
end
local function remember_verified()
  local lines = {}
  for _,b in ipairs(bindings) do
    local key = b.mac:lower().." "..b.node
    if started[b._slot] and verified[b._slot] then
      lines[#lines+1] = key.." "..verified[b._slot].."\n"
    end
  end
  -- Keep an unresolved reference recoverable if its subscription comes back.
  for _,b in ipairs(broken) do
    local key=b.mac:lower().." "..b.node
    if not started[b.slot] and identities[key] then lines[#lines+1]=key.." "..identities[key].."\n" end
  end
  table.sort(lines)
  local data=table.concat(lines)
  if data ~= optional(identity_path) then replace(identity_path,data) end
end

-- Reconcile desired per-slot settings even when the aggregate UCI hash and
-- listeners look healthy. Explicitly failed slots keep their retry backoff.
if mode == "check" then
  local sockets={}
  local listing=io.popen("netstat -lnpt 2>/dev/null")
  if listing then
    for line in listing:lines() do
      local port,pid=line:match("^tcp%S*%s+%d+%s+%d+%s+%S+:(%d+)%s+%S+%s+LISTEN%s+(%d+)/xray")
      if pid then sockets[pid..":"..port]=true end
    end
    listing:close()
  end
  local skipped = {}
  local expected = {}
  for n in optional(state.."/ready"):gmatch("%d+") do expected[tonumber(n)]=true end
  local f = io.open(state .. "/failed", "r")
  if f then for n in f:read("*a"):gmatch("%d+") do skipped[tonumber(n)] = true end; f:close() end
  for _, b in ipairs(bindings) do
    local i = b._slot
    if not skipped[i] then
      if not expected[i] then os.exit(1) end
      expected[i]=nil
      local pid=optional(state.."/"..i..".pid"):match("^%d+")
      local port=optional(state.."/"..i..".port"):match("^%d+")
      if not pid or not port or not sockets[pid..":"..port] or not core_owned(i,pid) then os.exit(1) end
      local node = uci:get_all("passwall", b.node)
      local ok, target = pcall(xray.gen_outbound, "passwall-smart-" .. i, node, "passwall-smart-target-" .. i)
      if not ok or type(target) ~= "table" then os.exit(1) end
      local pre
      if (node.protocol == "socks" or node.type == "Socks") and uci:get("passwall_smart", "relay", "enabled") == "1" then
        local pre_id = uci:get("passwall_smart", "relay", "preproxy_node") or ""
        if pre_id ~= "" then
          local pre_node = uci:get_all("passwall", pre_id)
          local good
          good, pre = pcall(xray.gen_outbound, "passwall-smart-pre-" .. i, pre_node, "passwall-smart-preproxy-" .. i)
          if not pre_node or not good or type(pre) ~= "table" then os.exit(1) end
        end
      end
      local desired = outbound_signature(target, pre)
      local recorded = readcmd("cat " .. shquote(state .. "/" .. i .. ".fingerprint") .. " 2>/dev/null")
      local recorded_node = readcmd("cat " .. shquote(state .. "/" .. i .. ".node") .. " 2>/dev/null")
      if not desired or desired ~= recorded or recorded_node ~= b.node
        or saved_signature(root .. "/binding-" .. i .. ".json", i) ~= desired then os.exit(1) end
    end
  end
  if next(expected) then os.exit(1) end
  return
end

-- A slot that cannot be deployed is skipped instead of aborting the deploy: its
-- device stays behind the fail-closed table (which covers every bound MAC) and
-- the other devices keep working, so one unreachable node never takes the rest
-- offline. Only the half-started process is dropped here - the recorded pid,
-- port and node of the instance that is (or was) serving this slot have to
-- stay, because the next attempt builds the replacement on the other port and
-- kills the old one once it is up. Clearing them would leave the old process
-- orphaned on the port the next attempt picks, and the slot could never be
-- rebuilt.
local repair=" "..(os.getenv("TK_REPAIR_SLOTS") or "").." "
local previous, retries, retry_key = {}, {}, {}
local due_only = os.getenv("TK_RETRY_DUE") == "1"
for line in optional(state .. "/retry-plan"):gmatch("[^\n]+") do
  local id, key, at, delay = line:match("^(%d+) (%S+) (%d+) (%d+)$")
  if id then previous[tonumber(id)]={key=key,at=tonumber(at),delay=tonumber(delay)} end
end
local function save_retries()
  local lines, earliest = {}, nil
  for i,r in pairs(retries) do
    lines[#lines+1]=string.format("%d %s %d %d\n", i,r.key,r.at,r.delay)
    earliest=math.min(earliest or r.at,r.at)
  end
  if earliest then
    replace(state.."/retry-plan",table.concat(lines))
    replace(state.."/retry-at",tostring(earliest).."\n")
  else
    os.remove(state.."/retry-plan"); os.remove(state.."/retry-at")
  end
end

local function slot_failed(i, mac, why)
  local old=previous[i]
  if mode=="apply" then
    local path=state.."/"..i..".down"
    if not old or old.key~=retry_key[i] or optional(path)=="" then
      replace(path,mac:lower().." "..uptime().."\n")
    end
  end
  local delay=45
  if due_only and old and old.key==retry_key[i] then delay=math.min(300,old.delay*2) end
  retries[i]={key=retry_key[i],at=uptime()+delay,delay=delay}
  local newpid = readcmd("cat " .. shquote(state .. "/" .. i .. ".newpid") .. " 2>/dev/null")
  stop_core(i, newpid)
  os.remove(state .. "/" .. i .. ".newpid")
  failed[#failed + 1] = i
  io.stderr:write("slot " .. i .. " not deployed: " .. why ..
    "; that device stays blocked, the next attempt retries it\n")
end

local endpoints = {}
local apply_snapshot = os.getenv("TK_APPLY_SNAPSHOT")
local published, last_count, last_at = {}, 0, nil
local function publish(final)
  -- At most one intermediate nft transaction every two seconds. Keep all
  -- unchanged slots, and never release a candidate before a real HTTPS reply.
  if not final and (mode ~= "apply" or #restarted == 0 or #live == last_count or
    (last_at and uptime()-last_at < 2)) then return end
  if mode == "apply" and apply_snapshot then
    local current=readcmd("{ uci -q show passwall_smart; uci -q show passwall; } | md5sum | cut -d' ' -f1")
    assert(current==apply_snapshot, "configuration changed before rule publication; retry required")
  end
  table.sort(live,function(a,b) return a._slot < b._slot end)
  -- Ranges must not overlap: this nft rejects a set with nested prefixes.
  local not_proxied = {
    "0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8",
    "169.254.0.0/16", "172.16.0.0/12", "192.168.0.0/16",
    "224.0.0.0/4", "240.0.0.0/4"
  }
  local lan_ip = tostring(uci:get("network", "lan", "ipaddr") or "")
  if lan_ip:match("^%d+%.%d+%.%d+%.%d+$") and not lan_ip:match("^10%.") and not lan_ip:match("^192%.168%.")
     and not lan_ip:match("^172%.1[6-9]%.") and not lan_ip:match("^172%.2[0-9]%.") and not lan_ip:match("^172%.3[01]%.")
     and not lan_ip:match("^127%.") and not lan_ip:match("^169%.254%.") then
    not_proxied[#not_proxied+1] = lan_ip .. "/32"
  end

  -- Lower priority numbers run first, and this chain has to beat the dnsmasq
  -- redirect. With dhcp.@dnsmasq[0].dns_redirect=1 the dnsmasq init installs
  -- "udp dport 53 redirect to :53" at priority -105, so a chain at dstnat - 2
  -- (-102) sits behind it: every bound device's query was answered by the local
  -- resolver and the per-device redirect silently saw nothing. dstnat - 10 puts
  -- the bound devices in front of it, while unbound devices keep using dnsmasq.
  local nft = {"delete table inet passwall_smart_incremental", "table inet passwall_smart_incremental {",
    " set not_proxied {", "  type ipv4_addr", "  flags interval",
    "  elements = { " .. table.concat(not_proxied, ", ") .. " }", " }",
    " chain dstnat {", "  type nat hook prerouting priority dstnat - 10; policy accept;"}
  for _,v in ipairs(live) do
    nft[#nft+1] = string.format("  ether saddr %s udp dport 53 counter redirect to :%d", v.mac, v.dns_port)
    nft[#nft+1] = string.format("  ether saddr %s tcp dport 53 counter redirect to :%d", v.mac, v.dns_port)
  end
  if #live > 0 then
    -- bound devices keep direct access to the router and the rest of the LAN
    nft[#nft+1] = "  ip daddr @not_proxied counter return"
  end
  for _,v in ipairs(live) do
    nft[#nft+1] = string.format("  ether saddr %s meta l4proto tcp counter redirect to :%d", v.mac, v.port)
  end
  nft[#nft+1] = " }"
  if #live > 0 then
    nft[#nft+1] = " chain udp_guard {"
    nft[#nft+1] = "  type filter hook prerouting priority mangle - 2; policy accept;"
    for _,v in ipairs(live) do
      nft[#nft+1] = string.format("  ether saddr %s ip daddr != @not_proxied udp dport != 53 counter reject with icmpx type port-unreachable", v.mac)
    end
    nft[#nft+1] = " }"
  end
  nft[#nft+1] = "}"
  writefile("/tmp/passwall-smart-incremental.nft", table.concat(nft, "\n") .. "\n")
  os.execute("nft list table inet passwall_smart_incremental >/dev/null 2>&1 || nft add table inet passwall_smart_incremental")
  assert(os.execute("nft -f /tmp/passwall-smart-incremental.nft") == 0, "nft apply failed")
  if mode~="apply" then return end
  last_count, last_at = #live, uptime()
  local ready = {}
  for i,v in pairs(started) do
    ready[#ready+1]=i
    if not published[i] then
      if v.oldpid ~= v.pid then stop_core(i, v.oldpid) end
      writefile(state .. "/" .. i .. ".pid", v.pid .. "\n")
      writefile(state .. "/" .. i .. ".port", tostring(v.port) .. "\n")
      writefile(state .. "/" .. i .. ".node", v.node .. "\n")
      writefile(state .. "/" .. i .. ".relay", v.relay .. "\n")
      writefile(state .. "/" .. i .. ".endpoint", endpoints[i] .. "\n")
      writefile(state .. "/" .. i .. ".fingerprint", v.fingerprint .. "\n")
      writefile(state .. "/" .. i .. ".dns_port", tostring(v.dns_port) .. "\n")
      writefile(state .. "/" .. i .. ".health_port", tostring(v.health_port) .. "\n")
      os.remove(state.."/"..i..".down")
      local testfile=state.."/"..i..".relay_probe"
      if v.relay~="direct" then replace(testfile,"1\n") else os.remove(testfile) end
      os.remove(state .. "/" .. i .. ".newpid")
      published[i]=true
    end
  end
  table.sort(ready)
  replace(state.."/ready", table.concat(ready," ").."\n")
end

-- Network verification is slow when the upstream is down. Keep one manager
-- owning rules/state, but overlap a small number of bounded curl workers.
-- Workers never touch nft, UCI, slot state or other proxy processes.
local health_pending, health_dir = {}, nil
local batch_limit,fast_count,slow_count=6,0,0
local function health_concurrency()
  local mem=optional("/proc/meminfo")
  local total=tonumber(mem:match("MemTotal:%s*(%d+)"))
  local available=tonumber(mem:match("MemAvailable:%s*(%d+)"))
  -- Compare without rounding (exactly 90% does not trigger protection).
  local pressure=total and total>0 and available and available*10 < total
  local flag="/var/run/passwall-smart-probe/pressure"
  if total and available and available*20>=total*3 then os.remove(flag)
  elseif pressure then
    local f=io.open(flag,"w");if f then f:close() end
  elseif total and available then
    local f=io.open(flag,"r");if f then pressure=true;f:close() end
  end
  if pressure then return 1 end
  local limit=6
  if total and available and total>=1536*1024 then
    local load=tonumber(optional("/proc/loadavg"):match("^[%d.]+"))
    if load and load<2 and available>=768*1024 then limit=15
    elseif load and load<3 and available>=512*1024 then limit=8 end
  end
  if optional("/var/run/passwall-smart-probe/cpu-high")=="1" then limit=math.min(limit,4) end
  local requested=tonumber(os.getenv("PW_SMART_HEALTH_JOBS") or "") or limit
  return math.max(1,math.min(limit,math.floor(requested)))
end

local next_relay,prior_relay,relay_result
local function finish_health(job)
  local verdict
  -- Read after checking liveness to catch a result published just before exit.
  local f = io.open(job.result, "r")
  if f then verdict = f:read("*l"); f:close() end
  if not verdict then
    -- A PID may have been recycled after an abnormal worker exit. Only signal
    -- our uniquely named worker, never an unrelated process with that PID.
    local command = readcmd("cat /proc/" .. job.worker .. "/cmdline 2>/dev/null | tr '\\000' ' '")
    if command and command:find(job.result, 1, true) then os.execute("kill " .. job.worker .. " 2>/dev/null") end
  end
  os.remove(job.result); os.remove(job.result .. ".tmp")
  if verdict == "1" and not candidate_alive(job.i, job.pid, job.port) then verdict = nil end
  local elapsed=uptime()-job.launched
  if verdict=="1" and elapsed<=4 then
    fast_count=fast_count+1;slow_count=0
    if fast_count>=3 then batch_limit=math.min(15,batch_limit+2);fast_count=0 end
  elseif elapsed>=10 then
    slow_count=slow_count+1;fast_count=0
    if slow_count>=3 then batch_limit=math.max(4,batch_limit-2);slow_count=0 end
  else fast_count=0;slow_count=0 end
  if job.trial and verdict then relay_result=(verdict=="1" or verdict=="2") end
  if verdict ~= "1" then
    slot_failed(job.i, job.mac, "its node did not answer a real request")
    return
  end
  started[job.i] = {pid=job.pid, oldpid=job.oldpid, port=job.port, node=job.node,
    dns_port=job.dns_port, relay=job.relay, fingerprint=job.fingerprint, health_port=job.health_port}
  restarted[#restarted + 1] = job.i
  local mac = mode == "apply" and job.mac:lower() or string.format("02:00:00:00:00:%02x", job.i)
  live[#live + 1] = {mac=mac, port=job.port, dns_port=job.dns_port, _slot=job.i}
end

local function collect_finished(wait)
  repeat
    local found=false
    for i=#health_pending,1,-1 do
      local job=health_pending[i]
      if optional(job.result)~="" or uptime() >= job.deadline or
         os.execute("kill -0 "..job.worker.." 2>/dev/null") ~= 0 then
        table.remove(health_pending,i)
        finish_health(job)
        found=true
      end
    end
    if #health_pending>0 or not wait then publish(false) end
    if found or not wait or #health_pending==0 then return end
    os.execute("sleep 1")
  until false
end
local function reserve_capacity()
  collect_finished(false)
  while #health_pending >= math.min(batch_limit,health_concurrency()) do collect_finished(true) end
end
local function queue_health(job)
  if not health_dir then
    health_dir = readcmd("mktemp -d /tmp/passwall-smart-health.XXXXXX")
    if not health_dir or not health_dir:match("^/tmp/passwall%-smart%-health%.[%w]+$") then health_dir = nil; return false end
  end
  if not job.pid or not job.pid:match("^%d+$") or tonumber(job.pid)<2 then return false end
  job.result = health_dir .. "/" .. job.i
  job.launched=uptime()
  job.deadline=job.launched+145
  local helper="/usr/libexec/passwall-smart/slot-health "
  local slotpid=job.i.." "..job.pid
  job.trial=job.relay~="direct" and next_relay~=prior_relay and relay_result==nil
  local fallback=job.trial and (" elif (set -- deploy; . /usr/libexec/passwall-smart/probe-budget; /usr/libexec/passwall-smart/probe-proxy "..(job.health_port+4000).." >/dev/null); then healthy=2;") or ""
  local worker = "( healthy=0; n=0; while [ $n -lt 20 ]; do " ..
    "if "..helper.."--candidate "..slotpid.." "..job.port.." >/dev/null 2>&1; then " ..
    "if (set -- deploy; . /usr/libexec/passwall-smart/probe-budget; /usr/libexec/passwall-smart/probe-proxy "..job.health_port.." deploy >/dev/null); then healthy=1;"..fallback.." fi; break; fi; " ..
    "if [ $n -gt 0 ]; then "..helper.."--owner "..slotpid.." || break; fi; " ..
    "n=$((n+1)); sleep 1; done; " ..
    "printf '%s\\n' \"$healthy\" > " .. shquote(job.result .. ".tmp") ..
    "; mv " .. shquote(job.result .. ".tmp") .. " " .. shquote(job.result) ..
    " ) >/dev/null 2>&1 < /dev/null & echo $!"
  job.worker = readcmd(worker)
  if not job.worker or not job.worker:match("^%d+$") then return false end
  health_pending[#health_pending + 1] = job
  return true
end
local function drain_health()
  while #health_pending > 0 do collect_finished(true) end
  if health_dir then os.execute("rmdir " .. shquote(health_dir) .. " 2>/dev/null") end
end

-- Keep permanent slot numbers, change only the candidate start order.
local online,ips,retired={},{},{}
for line in optional("/proc/net/arp"):gmatch("[^\n]+") do
  local ip,flags,mac,dev=line:match("^(%d+%.%d+%.%d+%.%d+)%s+%S+%s+(%S+)%s+(%S+)%s+%S+%s+(%S+)")
  if dev=="br-lan" and flags=="0x2" and valid_mac(mac) then
    online[mac:lower()]=true;ips[mac:lower()]=ip
  end
end
table.sort(bindings,function(a,b)
 local x,y=online[a.mac:lower()],online[b.mac:lower()]
 if x~=y then return x==true end
 return a._slot<b._slot
end)
local launches = {}
local previous_hash=optional(state.."/config.hash"):match("^%S+")
local unrelated_edit=previous_hash and apply_snapshot and previous_hash~=apply_snapshot
local requested_mac=os.getenv("TK_SINGLE_MAC")
if requested_mac then assert(optional(state.."/config.hash"):match("^%S+")==apply_snapshot,"Configuration changed") end
local found_single=false
local relay_trials={}
prior_relay=optional(state.."/verified-relay")

local first_offline
for _,b in ipairs(bindings) do
  local i = b._slot
  active_slots[i] = true
  local saved = root .. "/binding-" .. i .. ".json"
  local port_a = 12051 + (i - 1) * 2
  local port_b = port_a + 1
  local dns_port = 14050 + i
  local oldport = tonumber(readcmd("cat " .. shquote(state .. "/" .. i .. ".port") .. " 2>/dev/null"))
  if not oldport then
    local owner,number=optional(state.."/"..i..".retired"):match("^([%x:]+) (%d+)")
    if owner==b.mac:lower() and (tonumber(number)==port_a or tonumber(number)==port_b) then oldport=tonumber(number) end
  end
  local oldpid = readcmd("cat " .. shquote(state .. "/" .. i .. ".pid") .. " 2>/dev/null")
  local oldnode = readcmd("cat " .. shquote(state .. "/" .. i .. ".node") .. " 2>/dev/null")
  local node = uci:get_all("passwall", b.node)
  if node then
    endpoints[i] = json.stringify({b.mac:lower(), tostring(node.address or ""), tostring(node.port or "")})
  end
  local ok_target, desired_target = pcall(xray.gen_outbound, "passwall-smart-" .. i, node, "passwall-smart-target-" .. i)
  if not ok_target or type(desired_target) ~= "table" then desired_target = nil end
  local uses_relay = node and (node.protocol == "socks" or node.type == "Socks")
    and uci:get("passwall_smart", "relay", "enabled") == "1"
    and (uci:get("passwall_smart", "relay", "preproxy_node") or "") ~= ""
  local desired_pre, pre_error
  if uses_relay then
    local pre_id = uci:get("passwall_smart", "relay", "preproxy_node")
    local pre_node = uci:get_all("passwall", pre_id)
    local ok_pre, pre = pcall(xray.gen_outbound, "passwall-smart-pre-" .. i, pre_node, "passwall-smart-preproxy-" .. i)
    if not pre_node or not ok_pre or type(pre) ~= "table" then
      pre_error = "its relay node cannot be turned into an outbound"
    else desired_pre = pre end
  end
  local signature = not pre_error and outbound_signature(desired_target, desired_pre) or nil
  if signature then verified[i] = desired_pre and outbound_signature(desired_target,nil) or signature end
  retry_key[i]=b.mac:lower()..":"..(signature or "invalid")
  local old_signature = readcmd("cat " .. shquote(state .. "/" .. i .. ".fingerprint") .. " 2>/dev/null")
  -- A saved JSON can have been replaced by a failed candidate while the old
  -- core kept running. Without a recorded successful fingerprint, rebuild this
  -- slot once instead of assuming that the file describes the live process.
  local single=requested_mac and b.mac:lower()==requested_mac
  if single then assert(not found_single,"Ambiguous binding");found_single=true end
  local slot_relay = uses_relay and relay_sig or "direct"
  local reusable = not single and mode == "apply" and not previous[i] and not repair:find(" "..i..":"..(oldpid or "").." ",1,true) and oldport and oldpid and oldpid:match("^%d+$") and oldnode == b.node
    and signature and old_signature == signature and saved_signature(saved, i) == signature
    and candidate_alive(i, oldpid, oldport)
  -- The overview page asks the same port this deploy health-checks, so it can
  -- report whether the phone's proxy really carries traffic. Published for a
  -- reused instance too, which skips the port arithmetic below.
  local health_port = 13051 + (i - 1) * 2 + ((reusable and oldport or (oldport == port_a and port_b or port_a)) == port_b and 1 or 0)
  -- Alternate the DNS listener as well as the proxy listener. Older builds
  -- always used 14050+i, including when their TCP listener was on port B.
  local prev_dns=tonumber(optional(state.."/"..i..".dns_port")) or dns_port
  if reusable then dns_port=prev_dns
  elseif oldpid and prev_dns==dns_port then dns_port=15050+i end
  if mode=="apply" and not reusable then
    local mac=b.mac:lower()
    local record=state.."/"..i..".retired"
    local old=optional(state.."/"..i..".endpoint")
    if (oldport==port_a or oldport==port_b) and old:lower():find(mac,1,true) then
      replace(record,mac.." "..oldport.."\n")
    end
    local owner,number=optional(record):match("^([%x:]+) (%d+)")
    if owner==mac and (tonumber(number)==port_a or tonumber(number)==port_b) then
      retired[i]={mac=mac,port=tonumber(number),path=record}
    end
  end
  local retry=previous[i]
  if requested_mac and not single and not reusable and not retry then
    error("Another binding needs reconciliation; single restart deferred")
  end
  if (requested_mac and not single and retry) or (not single and (due_only or unrelated_edit) and retry and retry.key==retry_key[i] and uptime()<retry.at) then
    retries[i]=retry
    failed[#failed+1]=i
  elseif reusable then
    started[i] = {pid=oldpid, oldpid=oldpid, port=oldport, node=b.node, relay=slot_relay, fingerprint=signature,
                  dns_port=dns_port, health_port=health_port, reused=true}
    local mac = b.mac:lower()
    live[#live+1] = {mac=mac, port=oldport, dns_port=dns_port, _slot=i}
  else
    if not online[b.mac:lower()] and not first_offline then first_offline=#launches+1 end
    if uses_relay and desired_pre then
      next_relay=outbound_signature(desired_pre,nil)
      if next_relay and next_relay~=prior_relay then relay_trials[#launches+1]=b end
    end
    launches[#launches+1]=function()
      reserve_capacity()
      -- Everything below can fail on its own: a node that cannot be reached, a base
      -- config xray rejects, a port that never comes up. None of it may hold back
      -- the other devices, so each step reports a reason and skips this slot.
      local fail_reason
      repeat
      if not node then fail_reason = "the node it names no longer exists"; break end
      if node.type ~= "Xray" and node.type ~= "Socks" then
        fail_reason = "the node it names is not a proxy node"; break
      end
      if pre_error then fail_reason = pre_error; break end
      if not signature then fail_reason = "cannot fingerprint its outbound settings"; break end
      -- A candidate base only counts when it is a file that actually parses. An empty
      -- or truncated config - an interrupted write while a unit was killed mid-deploy
      -- - used to be taken at face value and then failed this slot forever with "its
      -- base config is unreadable"; nothing ever overwrote the broken file, so the
      -- device stayed blocked for good. Treating such a file as absent lets the next
      -- candidate (or the built-in skeleton) build the slot, and the deploy then
      -- rewrites the file with a good one.
      local function usable_base(path)
        if not path or #path == 0 then return nil end
        local content = optional(path)
        if not content or #content < 2 then return nil end
        local ok, parsed = pcall(json.parse, content)
        if not ok or type(parsed) ~= "table" then return nil end
        return parsed
      end
      local parsed_base
      for _, candidate in ipairs({
        readcmd("find /tmp/etc/passwall/acl -maxdepth 1 -type f -name " .. shquote("*_1120" .. i .. ".json") .. " | head -1") or "",
        readcmd("find /tmp/etc/passwall/acl -maxdepth 1 -type f -name '*_112*.json' | sort | head -1") or "",
        saved,
        readcmd("find " .. shquote(root) .. " -maxdepth 1 -type f -name 'binding-*.json' | sort | head -1") or "",
      }) do
        local parsed = usable_base(candidate)
        if parsed then
          parsed_base = parsed
          break
        end
      end
      local cfg
      if parsed_base then
        cfg = parsed_base
      else
        cfg = builtin_base()
      end
      local port = oldport == port_a and port_b or port_a
      local clean_inbounds, dns_found = {}, false
      for _,v in ipairs(cfg.inbounds or {}) do
        if not tostring(v.tag or ""):match("^passwall%-smart%-health%-%d+$") and v.tag~="tk-relay-test" then
          clean_inbounds[#clean_inbounds + 1] = v
        end
      end
      cfg.inbounds = clean_inbounds
      for _,v in ipairs(cfg.inbounds) do
        local inbound_port = tonumber(v.port)
        if v.tag == "tcp_redir" or v.tag == "udp_redir" or
           (inbound_port and ((inbound_port >= 11201 and inbound_port <= 11299) or
            (inbound_port >= 12051 and inbound_port < 13051))) then v.port = port end
        if v.tag == "dns-in" then
          v.port = dns_port
          v.listen = "0.0.0.0"
          dns_found = true
        end
      end
      if not dns_found then fail_reason = "its base config has no DNS inbound"; break end
      cfg.inbounds[#cfg.inbounds + 1] = {
        listen = "127.0.0.1",
        port = health_port,
        protocol = "socks",
        tag = health_inbound_tag(i),
        settings = {auth = "noauth", udp = false}
      }
      local target_tag, target_index, old_preproxy
      for _,r in ipairs((cfg.routing and cfg.routing.rules) or {}) do
        if r.ruleTag == "default" and r.outboundTag then target_tag = r.outboundTag; break end
      end
      for oi,v in ipairs(cfg.outbounds or {}) do
        if target_tag and v.tag == target_tag then
          target_index = oi
          old_preproxy = v.streamSettings and v.streamSettings.sockopt and v.streamSettings.sockopt.dialerProxy
          break
        end
      end
      if not target_tag or not target_index then
        fail_reason = "its base config has no default outbound"; break
      end
      -- The test must use this device's outbound even if the inherited config
      -- has an earlier domain rule that would send the test URL directly.
      cfg.routing.rules = pin_health_route(cfg.routing.rules, i, target_tag)

      local target = desired_target
      if type(target) ~= "table" then
        fail_reason = "its node cannot be turned into an outbound"; break
      end
      target.tag = target_tag
      target._id, target._flag, target._flag_proxy_tag = nil, nil, nil

      if old_preproxy then
        for oi=#cfg.outbounds,1,-1 do
          if cfg.outbounds[oi].tag == old_preproxy then
            table.remove(cfg.outbounds, oi)
            if oi < target_index then target_index = target_index - 1 end
          end
        end
      end

      local relay_on = uci:get("passwall_smart", "relay", "enabled") == "1"
      local pre_id = uci:get("passwall_smart", "relay", "preproxy_node")
      if (node.protocol == "socks" or node.type == "Socks") and relay_on and pre_id and pre_id ~= "" then
        local pre = desired_pre
        if type(pre) ~= "table" then
          fail_reason = "its relay node " .. pre_id .. " cannot be turned into an outbound"; break
        end
        pre.tag = "passwall-smart-preproxy-" .. i
        pre._id, pre._flag, pre._flag_proxy_tag = nil, nil, nil
        target.streamSettings = target.streamSettings or {}
        target.streamSettings.sockopt = target.streamSettings.sockopt or {}
        target.streamSettings.sockopt.dialerProxy = pre.tag
        cfg.outbounds[target_index] = target
        table.insert(cfg.outbounds, target_index + 1, pre)
        cfg.inbounds[#cfg.inbounds+1]={listen="127.0.0.1",port=health_port+4000,
          protocol="socks",tag="tk-relay-test",settings={auth="noauth",udp=false}}
        table.insert(cfg.routing.rules,2,{type="field",ruleTag="tk-relay-test",
          inboundTag={"tk-relay-test"},outboundTag=pre.tag})
      else
        if target.streamSettings and target.streamSettings.sockopt then target.streamSettings.sockopt.dialerProxy = nil end
        cfg.outbounds[target_index] = target
      end
      local path = saved
      local staged = root .. "/binding-" .. i .. ".new.json"
      cfg.log={loglevel="none",access="none",error="none"}
      local encoded=json.stringify(cfg,1)
      local unchanged=optional(saved)==encoded
      if unchanged then staged=saved else writefile(staged,encoded) end
      if os.execute("/usr/bin/xray run -test -c " .. shquote(staged) .. " >/dev/null 2>&1") ~= 0 then
        fail_reason = "xray rejected the config built from its node"; break
      end
      if not unchanged and not os.rename(staged,path) then fail_reason="cannot publish candidate config"; break end
      writefile("/tmp/passwall-smart-inc-"..i..".log","")
      local newpid = readcmd("/usr/libexec/passwall-smart/tk-deployment-budget slot-start " .. i)
      if not newpid or not newpid:match("^%d+$") then
        fail_reason = "cannot start managed Xray process"; break
      end
      local queued = queue_health({i=i, mac=b.mac, pid=newpid,
        oldpid=oldpid, port=port, node=b.node, relay=slot_relay, fingerprint=signature,
        health_port=health_port, dns_port=dns_port})
      if not queued then fail_reason = "cannot start bounded connectivity verification"; break end
      until true
      if fail_reason then slot_failed(i, b.mac, fail_reason) end
    end
  end
end

-- All unchanged bindings are known before the first early publication.
assert(not requested_mac or found_single,"Binding changed; reload the overview")
for n,launch in ipairs(launches) do
  if n==first_offline and n>1 and os.getenv("TK_BOOT")=="1" then
    collect_finished(false)
    publish(false)
    os.execute("sleep 1")
  end
  local trial=relay_trials[n]
  if trial and relay_result==false then
    slot_failed(trial._slot,trial.mac,"shared relay check failed; deferred")
  else
    launch()
    if trial and relay_result==nil then
      while #health_pending>0 do collect_finished(true) end
    end
  end
end
drain_health()
publish(true)
if mode == "apply" then
  -- Drop only stale DNAT TCP entries for a verified old port and LAN owner.
  if next(retired) then
    local fresh=optional("/proc/net/arp"):lower()
    for i,r in pairs(retired) do
      local ip=ips[r.mac]
      if started[i] then
        if ip and r.port~=started[i].port and
           ("\n"..fresh):find("\n"..ip:gsub("%.","%%.").."%s+%S+%s+0x2%s+"..r.mac.."%s+%S+%s+br%-lan%s") then
          os.execute("conntrack -D -f ipv4 -p tcp -s "..ip.." --dst-nat --reply-port-src "..r.port.." >/dev/null 2>&1")
        end
        os.remove(r.path)
      end
    end
  end
  -- The final rules now exclude failed devices. Retire only their own
  -- managed processes, including instances retained by earlier versions.
  for _,i in ipairs(failed) do active_slots[i]=nil end
  local rules=readcmd("nft -s list table inet passwall_smart_incremental | sha256sum")
  if rules then replace(state.."/rules.sha",rules.."\n") end
  if relay_result and next_relay then replace(state.."/verified-relay",next_relay) end
  remember_verified()
  save_retries()
  cleanup_inactive(active_slots)
else
  os.execute("nft delete table inet passwall_smart_incremental 2>/dev/null")
  for i,v in pairs(started) do stop_core(i, v.pid); os.remove(state .. "/" .. i .. ".newpid") end
end
if mode == "apply" then
  -- Every bound MAC, not only the ones that got a proxy: a device whose slot
  -- could not be deployed is blocked, and handing it the router's resolver
  -- would have its lookups answered locally while it waits for its node.
  local okd, errd = pcall(sync_dhcp_dns, bound)
  if not okd then
    io.stderr:write("dhcp dns sync failed: " .. tostring(errd) .. "\n")
    pcall(writefile, state .. "/dhcp.pending", "pending\n")
  end
  -- Remember the slots that could not be deployed. While this file is there the
  -- watchdog keeps retrying, so a node that comes back is picked up by itself.
  if #failed > 0 then
    writefile(state .. "/failed", table.concat(failed, " ") .. "\n")
  else
    os.remove(state .. "/failed")
  end
  -- The slots whose xray was (re)started by this cycle; the apply verification
  -- reads it back and checks only those logs.
  writefile(state .. "/restarted", table.concat(restarted, " ") .. "\n")
end

print(mode .. " ready for " .. #live .. " bindings")
if #failed > 0 then
  print(#failed .. " of " .. #bindings .. " binding(s) have no working node; their devices stay blocked")
end
print(slot_count .. " managed Wi-Fi devices; invalid or empty nodes are fail-closed")
