module("luci.controller.tk_crossborder", package.seeall)

local http = require "luci.http"
local jsonc = require "luci.jsonc"
local ubus = require "ubus"
local sys = require "luci.sys"

-- The navigation is this application. LuCI resolves the admin tree through the
-- root node, and that node must carry a non-empty title or every path under
-- /cgi-bin/luci answers 404 - so the root itself is named for the product and
-- the TK pages hang directly off it. Everything else keeps its page and its
-- URL, it just loses its menu title.
--
-- The node list's action endpoints (admin/phone/do/*) are registered by
-- luci.controller.passwall_smart instead: this dispatcher resolves a call target
-- as a bare function name inside the controller that registered the route, so a
-- forwarder here could not reach those functions at all.
function index()
  for _, p in ipairs({
    {"admin", "services", "passwall"},
    {"admin", "services", "passwall", "smart_bindings"},
    {"admin", "services", "passwall", "smart_nodes"},
    {"admin", "network", "wireless"},
    {"admin", "network", "network"},
    {"admin", "status", "wifihistory"},
    {"admin", "system", "reboot"},
    {"admin", "dashboard"},
    {"admin", "services", "nlbw"},
  }) do
    local n = node(unpack(p))
    if n then n.title = nil end
  end

  -- a JS view, not a template: template HTML is inserted via innerHTML in this
  -- SPA and its <script> would never run, so the polling must come from a view
  local overview = entry({"admin", "overview"}, view("tk/overview"), _("概览"), 1)
  overview.dependent = false
  overview.acl_depends = { "tk-crossborder" }
  local dashboard = entry({"admin", "tk_dashboard"}, template("tk_crossborder/dashboard"), nil)
  dashboard.acl_depends = { "tk-crossborder" }
  local status = entry({"admin", "tk_dashboard", "status"}, call("rust_status"))
  status.acl_depends = { "tk-crossborder" }
  status.leaf = true
  local events = entry({"admin", "tk_dashboard", "events"}, call("rust_status_events"))
  events.acl_depends = { "tk-crossborder" }
  events.leaf = true
  local bindings = entry({"admin", "tk_dashboard", "bindings"}, call("rust_binding_summary"))
  bindings.acl_depends = { "tk-crossborder" }
  bindings.leaf = true

  -- 设备绑定 is the page people use, and 节点管理 is a second tab inside it. The
  -- theme draws that strip from the children of the node three levels deep
  -- (renderTabMenu in the active theme) and lists at most two levels in the
  -- sidebar, so the container in between carries no title: it stays out of the
  -- sidebar while its two titled children become the tabs.
  local phone = entry({"admin", "phone"},
                      alias("admin", "phone", "pages", "bindings"), _("手机节点绑定"), 2)
  phone.dependent = false
  phone.acl_depends = { "tk-crossborder" }

  local pages = entry({"admin", "phone", "pages"}, nil, nil, 1)
  pages.dependent = false
  pages.acl_depends = { "tk-crossborder" }

  local bind = entry({"admin", "phone", "pages", "bindings"},
                     cbi("passwall_smart/bindings"), _("设备绑定"), 1)
  bind.dependent = false
  bind.acl_depends = { "tk-crossborder" }

  local nodes = entry({"admin", "phone", "pages", "nodes"},
                      cbi("passwall_smart/node_list"), _("节点管理"), 2)
  nodes.dependent = false
  nodes.acl_depends = { "tk-crossborder" }

  -- Opened from the node list. They sit in the same container so the tabs stay
  -- on screen, but they carry no title, which keeps them out of the strip.
  local ncfg = entry({"admin", "phone", "pages", "node_config"},
                     cbi("passwall_smart/node_config"), nil, 3)
  ncfg.dependent = false
  ncfg.leaf = true
  ncfg.acl_depends = { "tk-crossborder" }

  local simport = entry({"admin", "phone", "pages", "socks_import"},
                        template("passwall_smart/socks_import"), nil, 4)
  simport.dependent = false
  simport.acl_depends = { "tk-crossborder" }

  local wifi = entry({"admin", "wifi"}, template("tk_crossborder/wifi"), _("WiFi 网络"), 3)
  wifi.dependent = false
  wifi.acl_depends = { "luci-mod-network-config" }

  -- Points straight at the view rather than aliasing admin/system/reboot: that
  -- node carries no title (it is hidden), and an alias to an untitled node is
  -- reported unsatisfied, which silently dropped this entry from the menu.
  -- Both accounts get this page: it changes your own password, and root can also
  -- set the operator's. It needs no shell and no system pages, which is what
  -- keeps the operator account away from the rest of the system.
  local pw = entry({"admin", "tk_password"}, view("tk/password"), _("修改密码"), 4)
  pw.dependent = false
  pw.acl_depends = { "tk-crossborder" }

  -- 系统升级：上传升级包或固件、从网址升级、恢复出厂设置。菜单项挂的是刷写相关
  -- 的 ACL，客户账号看不到；每个端点还会再查一次当前账号必须是 root，因为这一页
  -- 能装包、能刷机、能清空整机。
  local upgrade = entry({"admin", "tk_upgrade"}, view("tk/upgrade"), _("系统升级"), 5)
  upgrade.dependent = false
  upgrade.acl_depends = { "luci-mod-system-flash" }

  local reboot = entry({"admin", "reboot"}, view("system/reboot"), _("重启"), 7)
  reboot.dependent = false
  reboot.acl_depends = { "luci-mod-system-reboot" }

  -- 升级页用到的端点。写成一组，免得七个入口把 index() 撑得看不清。
  for _, leaf in ipairs({
    { "tk_upgrade_info", "upgrade_info" },
    { "tk_upgrade_chunk", "upgrade_chunk" },
    { "tk_upgrade_verify", "upgrade_verify" },
    { "tk_upgrade_apply", "upgrade_apply" },
    { "tk_upgrade_url", "upgrade_url" },
    { "tk_upgrade_manifest", "upgrade_manifest" },
    { "tk_upgrade_reset", "upgrade_reset" },
    { "tk_backup_restore", "tk_backup_restore" },
  }) do
    local leaf_node = entry({"admin", leaf[1]}, call(leaf[2]))
    leaf_node.leaf = true
    leaf_node.acl_depends = { "luci-mod-system-flash" }
  end

  -- 备份下载是流式二进制，单独注册（不能走 JSON 回话的那组）。
  local backup_dl = entry({"admin", "tk_backup_download"}, call("tk_backup_download"))
  backup_dl.leaf = true
  backup_dl.acl_depends = { "luci-mod-system-flash" }

  local pwset = entry({"admin", "tk_passwd"}, call("set_password"))
  pwset.leaf = true
  pwset.acl_depends = { "tk-crossborder" }

  -- Polled by the overview page so its numbers move without reloading. Two
  -- /proc reads separated by a short wait give a rate rather than a total.
  local restart = entry({"admin","tk_restart_one"},call("restart_one"))
  restart.leaf=true
  restart.acl_depends={"tk-crossborder"}
  local live = entry({"admin", "tk_status"}, call("live_status"))
  live.leaf = true
  live.acl_depends = { "tk-crossborder" }

  -- The LAN address form on the WiFi page posts here.
  local lansave = entry({"admin", "tk_lan_save"}, call("lan_settings"))
  lansave.leaf = true
  lansave.acl_depends = { "tk-crossborder" }

  -- The WiFi settings form on the WiFi page posts here.
  local wifisave = entry({"admin", "tk_wifi_save"}, call("wifi_settings"))
  wifisave.leaf = true
  wifisave.acl_depends = { "tk-crossborder" }

end

local function read_numbers(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local line = f:read("*l") or ""
  f:close()
  local v = {}
  for n in line:gmatch("%d+") do v[#v + 1] = tonumber(n) end
  return v
end

local function read_value(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local s = f:read("*l")
  f:close()
  return tonumber(s)
end

local function net_totals(wan)
  local rx, tx
  local f = io.open("/proc/net/dev", "r")
  if f then
    for line in f:lines() do
      local dev, r, t = line:match("^%s*([^:]+):%s*(%d+)%s+%d+%s+%d+%s+%d+%s+%d+%s+%d+%s+%d+%s+%d+%s+(%d+)")
      if dev and wan and dev == wan.device then rx, tx = tonumber(r), tonumber(t) end
    end
    f:close()
  end
  return rx, tx
end

-- Each collector is wrapped by the caller: one unavailable source must not take
-- the whole page down, it just leaves that card empty.

local STATE = "/var/run/passwall-smart-incremental"
local PROBE_DIR = "/var/run/passwall-smart-probe"

-- Two gateways on purpose: the first is a plain 204 endpoint, the second answers
-- on any network that can reach the internet at all. Either one is enough.
local DIRECT_PROBE = "c=0; for u in http://connect.rom.miui.com/generate_204 http://www.baidu.com; do " ..
  "code=$(curl -4 --connect-timeout 4 --max-time 6 -sS -o /dev/null -w '%{http_code}' \"$u\" 2>/dev/null); " ..
  "[ \"$code\" = 204 ] || [ \"$code\" = 200 ] && c=1; done; echo $c"

local function read_line(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local s = f:read("*l")
  f:close()
  return s
end

-- Both probes run in the background and cache their last result: this request
-- answers with what is on disk, the next poll two seconds later picks up the
-- fresh one, and a slow node never stalls the page.
local function cached_probe(name, ttl, command, generation, queue)
  local path = PROBE_DIR .. "/" .. name
  local line = read_line(path) or ""
  local stamp, value, started
  local prefix = generation and generation .. " " or ""
  if generation then
    local saved
    stamp, saved, value, started = line:match("^(%d+)%s+(%S+)%s+(%S+)%s*(%d*)$")
    if saved ~= generation then stamp, value, started = nil, nil, nil end
  else
    stamp, value = line:match("^(%d+)%s+(%S+)$")
  end
  local now = os.time()
  local age = stamp and now - tonumber(stamp) or math.huge
  if generation and (value=="timeout" or value=="000" or value=="dns" or value=="landing" or value=="relay") then
    ttl=math.min(ttl,12)
  end
  if generation and value=="204" then
    local slot=tonumber(name:match("^health%-(%d+)$")) or 0
    local until_at=tonumber(read_line(PROBE_DIR.."/observe-"..slot) or "") or 0
    if until_at>now and until_at<=now+65 then ttl=10+slot%4
    elseif ttl==45 then ttl=50+slot%11 end
  end
  if generation and value=="confirming" then ttl=2 end
  if generation and value=="unverified" then ttl=8 end
  local refresh_window = generation and 28 or 10
  if age < 0 then age, stamp, value = math.huge, nil, nil end
  local refreshing = tonumber(started) and now >= tonumber(started) and now - tonumber(started) <= refresh_window
  if age > ttl and not refreshing then
    local function launch(offset)
      os.execute("mkdir -p " .. PROBE_DIR)
      -- Track when a refresh starts separately from the last completed test.
      -- Retaining a result during this short window must not renew its age.
      local keep = value or "pending"
      local record = generation and string.format("%d %s%s %d", tonumber(stamp) or 0, prefix, keep, now)
        or string.format("%d %s", now, keep)
      local pending = string.format("echo \"%s\" > %s.tmp && mv %s.tmp %s", record, path, path, path)
      local worker = string.format("v=$(%s); echo \"$(date +%%s) %s${v:-none}\" > %s.tmp && mv %s.tmp %s",
        command, prefix, path, path, path)
      if generation then
        -- Shared across tabs. Do not mark a sample pending until admitted.
        local gate = [=[
          exec 7>"@PATH.lock"
          flock -n 7 || exit 0
          @WAIT
          if [ -s "@PATH" ]; then
            read -r newer gen code busy < "@PATH"
            [ "$gen" != "@GEN" ] || [ "$newer" -lt "@NOW" ] || exit 0
          fi
          set -- page
          . /usr/libexec/passwall-smart/probe-budget || exit 75
          @PENDING || exit 1
          @WORK
        ]=]
        worker = gate:gsub("@WAIT",offset and offset>0 and ("sleep "..offset) or ":"):gsub("@NOW",tostring(now)):gsub("@GEN",generation):gsub("@PATH",path):gsub("@DIR",PROBE_DIR):gsub("@PENDING",pending):gsub("@WORK",function() return worker end)
      else
        os.execute(pending)
      end
      pcall(function() require("luci.sys").call("(" .. worker .. ") >/dev/null 2>&1 &") end)
    end
    if queue then
      queue[#queue+1] = {age=age, index=#queue+1, run=launch}
    elseif TK_PROBE_BUDGET > 0 then
      TK_PROBE_BUDGET = TK_PROBE_BUDGET - 1
      launch()
    end
  end
  if generation and age > ttl + refresh_window then return nil end
  if value and value ~= "none" and value ~= "pending" then return value end
  return nil
end

-- Queue only stale probes. Unchecked devices go first, then the oldest results.
-- The caller scales the per-request budget only on larger lists.
local function run_probes(queue)
  table.sort(queue, function(a,b)
    if a.age == b.age then return a.index < b.index end
    return a.age > b.age
  end)
  for i=1,math.min(#queue, TK_PROBE_BUDGET) do
    queue[i].run(math.floor((i-1)/2))
    TK_PROBE_BUDGET = TK_PROBE_BUDGET - 1
  end
end

local function listener_map()
  local ports = {}
  for _,path in ipairs({"/proc/net/tcp", "/proc/net/tcp6"}) do
    local f = io.open(path,"r")
    if f then
      for line in f:lines() do
        local port = line:match("^%s*%d+:%s*%x+:(%x+)%s+%S+%s+0A%s")
        if port then ports[tonumber(port,16)] = true end
      end
      f:close()
    end
  end
  return ports
end

local function proc_alive(pid)
  if not pid or not pid:match("^%d+$") then return false end
  local f = io.open("/proc/" .. pid .. "/comm", "r")
  if f then local comm=f:read("*l"); f:close(); return comm=="xray" end
  return false
end

-- Whether the phone's proxy really carries traffic, not merely that a binding
-- exists: a bound device can still be offline because its node is unreachable,
-- and that is the case worth showing.
local function instance_state(slot, port, ttl, listeners, queue)
  local pid = read_line(STATE .. "/" .. slot .. ".pid")
  local health_port = tonumber(read_line(STATE .. "/" .. slot .. ".health_port") or "")
  -- A state file can end up holding something unusable (an interrupted boot left
  -- the literal "nil" in every one of them on the test unit), and the page then
  -- shows 检测中 for that device forever. The health port follows from the proxy
  -- port - one slot carries two ports, and the health port mirrors which of the
  -- two is in use - so it can be worked out instead.
  if not health_port and port then
    health_port = 13051 + (slot - 1) * 2 + (port % 2 == 0 and 1 or 0)
  end
  local up = proc_alive(pid) and listeners[port] == true and listeners[health_port] == true
  if not up or not health_port then return up, nil end
  local code = cached_probe("health-" .. slot, ttl,
    "/usr/libexec/passwall-smart/probe-detail " .. string.format("%d %d",slot,health_port),
    "v7:" .. pid .. ":" .. health_port, queue)
  if code == nil then return up, nil end
  if code=="confirming" then return up,nil,"连续两次检测失败，正在复核" end
  if code=="unverified" then return up,nil,"DNS 检测暂不可用" end
  if code=="dns" then return up,false,"专用 DNS 解析检测失败" end
  if code=="landing" then return up,false,"中转检测通过，落地链路检测失败" end
  if code=="relay" then return up,false,"中转与完整链路检测均失败" end
  if code=="timeout" then return up,false,"联网检测超时" end
  return up, code == "204" or code:match("^204:[%d.]+$") ~= nil
end

local function active_proxy_redirects()
  local active = {}
  local rules = require("luci.sys").exec("nft -j list chain inet passwall_smart_incremental dstnat 2>/dev/null")
  local data = jsonc.parse(rules or "") or {}
  for _, item in ipairs(data.nftables or {}) do
    local rule = item.rule
    local expr = rule and rule.expr or {}
    if #expr == 4 and expr[3].counter and type(expr[4].redirect) == "table" then
      local source, selector = expr[1].match, expr[2].match
      local field = source and source.left and source.left.payload
      if field and field.protocol == "ether" and field.field == "saddr"
        and source.op == "==" and type(source.right) == "string"
        and selector and selector.op == "==" and selector.left then
        local target
        local port_field = selector.left.payload
        local protocol_field = selector.left.meta
        if port_field and port_field.field == "dport" and tonumber(selector.right) == 53
          and (port_field.protocol == "tcp" or port_field.protocol == "udp") then
          target = "dns_" .. port_field.protocol
        elseif protocol_field and protocol_field.key == "l4proto"
          and (selector.right == "tcp" or selector.right == 6) then
          target = "tcp"
        end
        if target then
          local mac = source.right:lower()
          local entry = active[mac] or {}
          entry[target] = entry[target] or tonumber(expr[4].redirect.port)
          active[mac] = entry
        end
      end
    end
  end
  return active
end

local function collect_wan()
  local conn = ubus.connect()
  if not conn then return nil end
  local ok, st = pcall(function() return conn:call("network.interface.wan", "status", {}) end)
  conn:close()
  if not ok or type(st) ~= "table" then return nil end
  local ip, mask = "", ""
  local a = (st["ipv4-address"] or {})[1]
  if a then ip, mask = a.address or "", a.mask or "" end
  local gw = ""
  for _, r in ipairs(st.route or {}) do
    if r.target == "0.0.0.0" then gw = r.nexthop or "" break end
  end
  return {
    up = st.up and true or false,
    proto = st.proto or "",
    device = st.l3_device or st.device or "",
    ip = ip,
    mask = mask,
    gateway = gw,
    uptime = tonumber(st.uptime) or 0,
    online = cached_probe("internet", 20, DIRECT_PROBE),
  }
end

local function collect_wifi(associated)
  -- Everything is read in two phases on purpose. Opening a second popen while
  -- iterating the first one makes the read fail with "Interrupted system call",
  -- so the interface list is collected first and the pipes are closed before
  -- anything else is spawned.
  local ifaces = {}
  local p = io.popen("iwinfo 2>/dev/null")
  if p then
    for line in p:lines() do
      local iface = line:match("^(%S+)%s+ESSID:")
      if iface then ifaces[#ifaces + 1] = iface end
    end
    p:close()
  end

  local out = {}
  for _, iface in ipairs(ifaces) do
    local entry = { iface = iface }
    local q = io.popen("iwinfo " .. iface .. " info 2>/dev/null")
    if q then
      for l in q:lines() do
        entry.ssid = entry.ssid or l:match('ESSID: "(.-)"')
        local ch, mhz = l:match("Channel: (%d+) %(([%d%.]+) GHz%)")
        if ch then
          entry.channel = tonumber(ch)
          entry.band = (tonumber(mhz) or 0) >= 4 and "5G" or "2.4G"
        end
        entry.rate = entry.rate or l:match("Bit Rate: (.-)%s*$")
        entry.signal = entry.signal or l:match("Signal: (-?%d+) dBm")
      end
      q:close()
    end
    out[#out + 1] = entry
  end

  -- client counts, again one pipe at a time
  local radios = {}
  local c = io.popen("ubus list 'hostapd.*' 2>/dev/null")
  if c then
    for line in c:lines() do
      local iface = line:match("^hostapd%.(%S+)$")
      if iface then radios[#radios + 1] = iface end
    end
    c:close()
  end

  for _, iface in ipairs(radios) do
    local n = 0
    local q=iface:match("^[%w_.%-]+$") and io.popen("iw dev "..iface.." station dump 2>/dev/null")
    if q then
      local row
      for line in q:lines() do
        local mac=line:match("^Station (%x%x:%x%x:%x%x:%x%x:%x%x:%x%x)")
        if mac then
          row={iface=iface};n=n+1
          if associated then associated[mac:lower()]=row end
        elseif row then
          -- AP transmit is handset download.
          row.down=row.down or tonumber(line:match("^%s*tx bytes:%s*(%d+)"))
          row.up=row.up or tonumber(line:match("^%s*rx bytes:%s*(%d+)"))
          row.age=row.age or tonumber(line:match("^%s*connected time:%s*(%d+)"))
        end
      end
      q:close()
    end
    if n==0 and iface:match("^[%w_.%-]+$") then
      local h=io.popen("ubus call hostapd."..iface.." get_clients 2>/dev/null")
      if h then
        for mac in (h:read("*a") or ""):gmatch('"(%x%x:%x%x:%x%x:%x%x:%x%x:%x%x)"%s*:') do
          if associated then associated[mac:lower()]={iface=iface} end
          n=n+1
        end
        h:close()
      end
    end
    for _, e in ipairs(out) do
      if e.iface == iface then e.clients = n end
    end
  end

  return out
end

-- per-device totals from nlbwmon, keyed by MAC
local function live_rates(clients,now)
  local nx=require("nixio")
  local function writeall(fd,data)
    local offset=0
    while offset<#data do
      local n=fd:write(data:sub(offset+1))
      assert(n and n>0)
      offset=offset+n
    end
    return true
  end
  local path="/tmp/tk-live-rate"
  local function header()
    local s=read_line(path)
    if not s or not s:match("^v2 ") then return {} end
    return jsonc.parse(s:sub(4)) or {}
  end
  local ips={}
  for _,c in ipairs(clients) do
    if c.link=="arp" and c.ip and c.ip~="" then ips[c.ip]=c.mac:lower() end
  end
  local function cached(h)
    local result={}
    if h.at and now-h.at>=-1 and now-h.at<=4 then
      for ip,m in pairs(ips) do if h.ips[ip]==m then result[m]=h.rates[m] end end
    end
    return result
  end
  local old=header()
  if old.at and now>=old.at and now-old.at<1.4 then return cached(old) end
  local lock=nx.open("/tmp/tk-rate.lock","w",600)
  if not lock or not lock:lock("tlock") then if lock then lock:close() end;return cached(old) end
  local ok,result=pcall(function()
    old=header()
    local dt=now-(old.at or -100)
    if old.at and dt>=-1 and dt<1.4 then return cached(old) end
    local valid=dt>=1.4 and dt<=6
    local rates,prior={},{}
    local src=valid and io.open(path,"r")
    if src then
      src:read("*l")
      for line in src:lines() do
        local k,v=line:match("^(%S+) (.+)$")
        if k then prior[k]=v end
      end
      src:close()
      for ip,m in pairs(ips) do
        if old.ips[ip]==m then rates[m]={up=0,down=0} end
      end
    end
    local tmp=path..".flows"
    local out=nx.open(tmp,"w",600)
    if not out then return {} end
    local buf={}
    local function flush()
      if #buf==0 then return end
      assert(writeall(out,table.concat(buf)));buf={}
    end
    if next(ips) then
      local f=assert(io.open("/proc/net/nf_conntrack","r"))
      for line in f:lines() do
        local ip=line:match("^ipv4%s+.-src=([%d.]+) ")
        local mac=ips[ip]
        if mac then
          local dest,sp,dp,up,down=line:match(" dst=([%d.]+) sport=(%d+) dport=(%d+).-bytes=(%d+).-bytes=(%d+)")
          if down then
            local key=ip.."/"..line:match("^ipv4%s+%d+%s+(%w+)").."/"..dest.."/"..sp.."/"..dp
            local r=rates[mac]
            if r then
              local a,b=(prior[key] or "0 0"):match("^(%d+) (%d+)$")
              r.up=r.up+math.max(0,tonumber(up)-tonumber(a))/dt
              r.down=r.down+math.max(0,tonumber(down)-tonumber(b))/dt
            end
            buf[#buf+1]=key.." "..up.." "..down.."\n"
            if #buf>=256 then flush() end
          end
        end
      end
      f:close()
    end
    flush();out:close()
    local dest=assert(nx.open(path..".new","w",600))
    assert(writeall(dest,"v2 "..jsonc.stringify({at=now,ips=ips,rates=rates}).."\n"))
    local chunk=assert(io.open(tmp,"r"))
    while true do
      local bytes=chunk:read(32768)
      if not bytes then break end
      assert(writeall(dest,bytes))
    end
    chunk:close();dest:close()
    assert(os.rename(path..".new",path))
    return rates
  end)
  os.remove(path..".flows")
  if not ok then os.remove(path..".new") end
  lock:close()
  return ok and result or {}
end
local function collect_traffic(clients)
  local by_mac, wanted = {}, {}
  for _, client in ipairs(clients) do wanted[client.mac:lower()] = true end
  if not next(wanted) then return by_mac end
  local p = io.popen("(umask 077; f=/tmp/tk-flow.csv; flock 7 || exit 1; now=$(cut -d. -f1 /proc/uptime); last=$(cat $f.time 2>/dev/null || echo -10); if [ $((now-last)) -ge 5 ] || [ ! -f $f ]; then nlbw -c csv -g mac -o - > $f.new 2>/dev/null && mv $f.new $f && echo $now > $f.time; fi; cat $f) 7>/tmp/tk-flow.lock")
  if not p then return by_mac end
  for line in p:lines() do
    local mac, rx, tx = line:match('^"([0-9a-fA-F:]+)"%s+%S+%s+(%d+)%s+%S+%s+(%d+)')
    if mac and wanted[mac:lower()] then
      by_mac[mac:lower()] = { rx = tonumber(rx) or 0, tx = tonumber(tx) or 0 }
    end
  end
  p:close()
  return by_mac
end

-- The monitor owns the nft checks. The dashboard reads one atomic, short-lived
-- snapshot and matches by MAC, never by row position or proxy slot number.
local function guard_summary(bindings)
  local reasons = {
    stale="巡检结果已过期", config="配置读取失败，已保留上次名单",
    missing="无法读取绑定和备用名单", primary="主拦截规则加载失败",
    secondary="第二层拦截规则尚未就绪", storage="保护名单或状态写入失败",
    waiting="等待设备 IP 或连接复核", neighbors="无法读取局域网设备地址",
    flows="旧连接尚未确认清除，将自动重试", retained="配置中缺少这台设备，仍保留拦截"
  }
  local ok,data = pcall(jsonc.parse,read_line("/var/run/tk-guard/status") or "")
  local now = tonumber((read_line("/proc/uptime") or ""):match("^[%d.]+"))
  local age = ok and type(data)=="table" and type(data.at)=="number" and now and now-data.at
  if not age or age<0 or age>12 then data={error="stale"} end
  local states = type(data.devices)=="table" and data.devices or {}
  local summary = {booting=data.error=="stale" and now and now<45 or false,drops=data.drops,error=data.error, message=reasons[data.error], failed=0, pending=0, details={}}
  local seen = {}
  local function add(m,name,reason)
    if seen[m] then return end
    seen[m]=true
    if reason=="ok" then return end
    local key = reason=="waiting" and "pending" or "failed"
    summary[key]=summary[key]+1
    summary.details[#summary.details+1]={mac=m:upper(),name=name,reason=reason,message=reasons[reason]}
  end
  for _,b in ipairs(bindings) do
    local m=b.mac:lower()
    b.guard = data.error or states[m] or "waiting"
    b.guard_message = reasons[b.guard]
    add(m,b.name,b.guard)
  end
  for m in pairs(states) do
    if not seen[m] then add(m,"保留的绑定",data.error or "retained") end
  end
  return summary
end

-- bindings, their nodes, and whether the relay is on
local function collect_proxy(bindings_only)
  local cursor = require("luci.model.uci").cursor()
  local bindings = {}
  local pre = cursor:get("passwall_smart", "relay", "preproxy_node") or ""
  local pre_node = pre ~= "" and cursor:get_all("passwall", pre) or nil
  local relay_enabled = cursor:get("passwall_smart", "relay", "enabled") == "1"
  local check_relay = relay_enabled and pre_node
  local relay = { enabled = relay_enabled, node_id = pre, total = 0, ready = 0, failed = 0 }
  local running = false
  -- The slot number is what the manager names its per-device state files after:
  -- every binding section counts, usable or not, so the numbering lines up.
  local slot = 0
  local sample_at=tonumber((read_line("/proc/uptime") or ""):match("^%d+"))
  local failed = " " .. (read_line(STATE .. "/failed") or "") .. " "
  local ready = " " .. (read_line(STATE .. "/ready") or "") .. " "
  local redirects = ready ~= "  " and active_proxy_redirects() or {}
  local listeners, queue = listener_map(), {}
  local probe_ttl = bindings_only and 90 or 45
  cursor:foreach("passwall_smart", "binding", function(s)
    local node_id = s.node
    local node = node_id and node_id ~= "" and cursor:get_all("passwall", node_id) or nil
    local ok = node and (node.type == "Xray" or node.type == "Socks") or false
    local uses_relay = relay_enabled and pre ~= "" and node
      and (node.type == "Socks" or node.protocol == "socks")
    local expected_relay = uses_relay and ("1:" .. pre) or "direct"
    -- The manager numbers one slot per MAC of a row, in this same order (the
    -- first field, then the second), because the state files it names after that
    -- number are how this page knows whether a device is really proxied.
    for field, mac in ipairs({ s.mac or "", s.mac2 or "" }) do
      if mac:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") then
        slot = slot + 1
        local slot_key = " " .. slot .. " "
        local slot_failed = failed:find(slot_key, 1, true) ~= nil
        local slot_ready = ready:find(slot_key, 1, true) ~= nil
        local endpoint = ok and jsonc.stringify({mac:lower(), tostring(node.address or ""), tostring(node.port or "")})
        local endpoint_matches = slot_ready and ok and read_line(STATE .. "/" .. slot .. ".endpoint") == endpoint
        local active = redirects[mac:lower()]
        local port = active and tonumber(read_line(STATE .. "/" .. slot .. ".port") or "")
        local dns_port = tonumber(read_line(STATE .. "/" .. slot .. ".dns_port") or "") or (14050 + slot)
        local redirects_ready = port and active.tcp == port
          and active.dns_tcp == dns_port and active.dns_udp == dns_port
        -- A failed replacement can leave the old process running for the next
        -- retry. Only the published ready list says which slots received rules.
        local deployed = endpoint_matches and not slot_failed
          and not not redirects_ready
          and (not uses_relay or pre_node ~= nil)
          and read_line(STATE .. "/" .. slot .. ".node") == node_id
          and read_line(STATE .. "/" .. slot .. ".relay") == expected_relay
        local up, health, detail = false, nil
        if deployed then
          up, health, detail = instance_state(slot, port, probe_ttl, listeners, queue)
          if not listeners[dns_port] then health=false;detail="DNS 端口未监听" end
        end
        running = running or up
        if check_relay and uses_relay then
          relay.total = relay.total + 1
          if deployed and up then
            if health == true then relay.ready = relay.ready + 1 end
            if health == false then relay.failed = relay.failed + 1 end
          elseif slot_failed then
            relay.failed = relay.failed + 1
          end
        end
        local seconds
        if sample_at and health==false then
          local pid,port_id,since=(read_line(PROBE_DIR.."/fault-"..slot) or ""):match("^(%d+):(%d+) (%d+)")
          if since and pid==read_line(STATE.."/"..slot..".pid") and port_id==read_line(STATE.."/"..slot..".health_port") then
            seconds=math.max(0,sample_at-tonumber(since))
          end
        elseif sample_at and slot_failed then
          local who,since=(read_line(STATE.."/"..slot..".down") or ""):match("^([^ ]+) (%d+)")
          if who==mac:lower() then seconds=math.max(0,sample_at-tonumber(since)) end
        end
        bindings[#bindings + 1] = {
          fault_seconds=seconds,row_id=s[".name"],remark=s.name or "",
          last_ok=tonumber((read_line(PROBE_DIR.."/ok-"..slot) or ""):match("^"..(read_line(STATE.."/"..slot..".pid") or "x").." (%d+)$")),
          slot = slot,
          name = (s.name and s.name ~= "") and s.name or "未命名",
          mac = mac:upper(),
          node = node and (node.remarks or node_id) or "",
          address = node and node.address or "",
          port = node and node.port or "",
          ok = ok,
          up = up,
          -- Passed through as-is: "and/or nil" would turn a failed probe into the
          -- same nil as "not probed yet", and the page cannot tell those apart.
          health = health, _via=uses_relay,
          reason = not ok and "未选择可用节点" or
            (uses_relay and not pre_node and "前置中转配置不可用") or
            (slot_failed and "节点启动或联网验证失败，等待重试") or
            (not deployed and "配置或转发规则尚未生效") or
            (not up and "代理进程或监听端口异常") or
            detail or (health==nil and "正在检测") or
            (not health and (uses_relay and "中转或落地节点联网检测失败" or "落地节点联网检测失败")) or "代理正常",
          section = bindings_only and s[".name"] or nil,
          field = bindings_only and (field == 1 and "mac" or "mac2") or nil,
          node_id = node_id or "",
          expiry=node_id and node_id:match("^[%w_%-]+$") and read_line("/etc/tk-expiry/"..node_id) or nil,
          deployed = deployed,
        }
      end
    end
  end)
  -- Allow for a full rotation plus two polls of slack on large tables.
  local per_round=bindings_only and 15 or 18
  TK_PROBE_BUDGET=math.max(TK_PROBE_BUDGET,math.min(8,math.ceil(slot/per_round)))
  run_probes(queue)
  for _,b in ipairs(bindings) do
    if b._via and b.health==false and relay.failed>=2 and relay.ready==0 and b.reason=="中转或落地节点联网检测失败" then
      b.reason="疑似共用中转异常 · "..b.reason
    elseif b._via and b.health==false and relay.ready>0 and b.reason=="中转或落地节点联网检测失败" then
      b.reason="疑似落地节点异常，同中转有其他设备通过"
    end
    b._via=nil
  end
  local duplicates={}
  for n in (read_line(STATE.."/duplicates") or ""):gmatch("%d+") do duplicates[tonumber(n)]=true end
  local failures=0
  for _,b in ipairs(bindings) do if b.health==false then failures=failures+1 end end
  local no_route=false
  if failures>=2 then
    local routes=io.open("/proc/net/route","r")
    if routes then
      no_route=true
      for line in routes:lines() do if line:match("^%S+%s+00000000%s") then no_route=false;break end end
      routes:close()
    end
  end
  for i,b in ipairs(bindings) do
    if b.health==false and no_route then b.reason="多台异常，未发现 IPv4 默认路由" end
    if duplicates[i] then b.reason=b.reason.." · 检出重复代理进程" end
  end
  local guard = guard_summary(bindings)
  if bindings_only then
    relay.node_exists = pre_node ~= nil
    return { bindings = bindings, relay = relay, guard=guard }
  end
  table.sort(bindings, function(a,b)
    if a.name==b.name then return a.slot<b.slot end
    return a.name<b.name
  end)
  local candidates=0
  cursor:foreach("passwall","nodes",function(n)
    local p=tonumber(n.port)
    if n[".name"]~=pre and n.type=="Xray" and n.passwall_smart~="1" and n.protocol and n.protocol~="socks" and n.protocol~="http" and n.protocol:sub(1,1)~="_" and n.address and n.address:match("^[%w][%w%.%-]*$") and p and p>0 and p<65536 then candidates=candidates+1 end
  end)

  local guarded = #bindings > 0 and not guard.error and guard.failed==0 and guard.pending==0

  return {
    bindings = bindings,
    auto_switch=cursor:get("passwall_smart","relay","auto_switch")=="1",
    candidates=candidates,
    relay_verify=read_line("/var/run/tk-relay/postcheck"),
    offload=cursor:get("firewall","@defaults[0]","flow_offloading")=="1",
    rev=(read_line(STATE.."/config.hash") or ""):sub(1,16),
    switched=(read_line("/var/run/tk-relay/last-event") or ""):match("(%d%d:%d%d)$"),
    enabled = relay_enabled,
    relay_node = pre_node and (pre_node.remarks or pre) or "",
    running = running,
    guarded = guarded,
    guard = guard,
    dhcp_pending = not not require("nixio.fs").access(STATE .. "/dhcp.pending"),
  }
end

-- Which account the current session belongs to. The page uses it to decide
-- whether to offer the operator section, and the setter uses it to refuse
-- anything other than your own account.
local function session_user()
  local dispatcher = require "luci.dispatcher"
  local sid = dispatcher.context and dispatcher.context.authsession
  if not sid then return nil end
  local conn = ubus.connect()
  if not conn then return nil end
  local ok2, res = pcall(function()
    return conn:call("session", "get", { ubus_rpc_session = sid })
  end)
  conn:close()
  if ok2 and type(res) == "table" and type(res.values) == "table" then
    return res.values.username
  end
  return nil
end

-- The templates need to know who is looking, and LuCI's is_authenticated does
-- not hand the user name back in this build, so the same lookup the password
-- endpoint uses is exposed here.
function current_user()
  return session_user() or ""
end

-- Changing a password needs no shell and no system page, so the operator account
-- can be given this and nothing else. The dashboard page posts here; a GET only
-- reports who you are.
function set_password()
  local reply
  local me = session_user()
  local dispatcher = require "luci.dispatcher"
  local token = dispatcher.context and dispatcher.context.authtoken

  if http.getenv("REQUEST_METHOD") ~= "POST" then
    reply = { user = me, can_edit_operator = (me == "root") }
  elseif not token or http.formvalue("token") ~= token then
    reply = { error = "会话校验失败，请刷新页面后重试" }
  elseif not me then
    reply = { error = "无法识别当前登录账号" }
  else
    local sys = require "luci.sys"
    local new = http.formvalue("new") or ""
    local action = http.formvalue("action") or "self"
    if #new < 6 then
      reply = { error = "新密码至少 6 位" }
    elseif action == "self" then
      if not sys.user.checkpasswd(me, http.formvalue("current") or "") then
        reply = { error = "当前密码不正确" }
      else
        local rv = sys.user.setpasswd(me, new)
        if rv == 0 or rv == true then
          reply = { ok = true, user = me }
        else
          reply = { error = "系统拒绝了这个新密码，请换一个再试" }
        end
      end
    elseif action == "operator" then
      if me ~= "root" then
        reply = { error = "只有 root 可以修改客户账号的密码" }
      else
        local rv = sys.user.setpasswd("admin", new)
        if rv == 0 or rv == true then
          reply = { ok = true, user = "admin" }
        else
          reply = { error = "系统拒绝了这个新密码，请换一个再试" }
        end
      end
    else
      reply = { error = "未知操作" }
    end
  end

  http.prepare_content("application/json")
  http.write(jsonc.stringify(reply))
end

function restart_one()
  local ctx=require("luci.dispatcher").context
  local mac=(http.formvalue("mac") or ""):lower()
  local reply={error="请用 root 登录并刷新页面"}
  if http.getenv("REQUEST_METHOD")=="POST" and ctx and ctx.authtoken and ctx.authtoken==http.formvalue("token") and session_user()=="root" then
    reply={error="设备无有效节点、绑定重复或正在应用，请刷新后重试"}
    if mac:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") and not require("nixio.fs").access(STATE.."/pending") then
      local cur=require("luci.model.uci").cursor()
      local count,valid=0,false
      cur:foreach("passwall_smart","binding",function(s)
        for _,key in ipairs({"mac","mac2"}) do
          if (s[key] or ""):lower()==mac then
            count=count+1
            local typ=s.node and cur:get("passwall",s.node,"type")
            valid=typ=="Xray" or typ=="Socks"
          end
        end
      end)
      if count==1 and valid then
        local result=os.execute("( TK_SINGLE_MAC="..mac.." /usr/libexec/passwall-smart/incremental-apply ) </dev/null >/dev/null 2>&1 &")
        if result==0 then reply={queued=true} end
      end
    end
  end
  http.prepare_content("application/json")
  http.write(jsonc.stringify(reply))
end

-- One lookup per live listener and MAC. Keep completed results until the listener changes.
local function compare_exit(proxy,wan)
 if not wan or not wan.up or proxy.applying or not wan.device:match("^[%w_.%-]+$") then return end
 local keys={}
 for _,b in ipairs(proxy.bindings or {}) do
  if b.up and b.deployed then
   local pid=tonumber(read_line(STATE.."/"..b.slot..".pid"))
   if pid then keys[#keys+1]=tostring(pid) end
  end
 end
 if #keys==0 then return end
 table.sort(keys)
 local key=table.concat(keys,"-").."-"..wan.device.."-"..(wan.ip or "")
 if not key:match("^[%w_.%-]+$") then return end
 local wan_since=wan.uptime>0 and os.time()-wan.uptime-2 or 0
 local path=PROBE_DIR.."/wan-exit"
 local id,ip,stamp=(read_line(path) or ""):match("^(%S+) (%S+)%s*(%d*)$")
 if id~=key or (tonumber(stamp) or 0)<wan_since or ((ip=="failed" or ip=="pending") and os.time()-(tonumber(stamp) or 0)>=30) then
  local cmd=[=[
   exec 7>"$path.lock";flock -n 7 || exit 0
   suffix=""
   if [ -s "$path" ] && read -r prev val stamp < "$path" && [ "$prev" = "$key" ] && [ "${stamp:-0}" -ge "$wan_since" ]; then
    case "$val" in failed|pending) [ "$(($(date +%s)-${stamp:-0}))" -ge 30 ] || exit 0; suffix=2 ;; *) exit 0 ;; esac
   fi
   echo "$key pending$suffix $(date +%s)" > "$path.tmp" && mv "$path.tmp" "$path" || exit 1
   ip="$(curl -q -4 --interface "if!$dev" --noproxy '*' -fsS --max-time 6 --max-filesize 1500 https://www.cloudflare.com/cdn-cgi/trace | sed -n 's/^ip=//p')" || ip=failed
   echo "$ip" | awk -F. 'NF!=4 || NR!=1 {exit 1} {for(i=1;i<=4;i++)if($i!~/^[0-9]+$/ || $i>255)exit 1}' || ip=failed
   [ "$ip" != failed ] || ip="failed$suffix"
   echo "$key $ip $(date +%s)" > "$path.tmp" && mv "$path.tmp" "$path"
  ]=]
  require("luci.sys").call("(path="..path..";key="..key..";dev="..wan.device..";wan_since="..wan_since.."; "..cmd..") </dev/null >/dev/null 2>&1 &")
 elseif ip and ip:match("^%d+%.%d+%.%d+%.%d+$") then
  for _,b in ipairs(proxy.bindings) do if b.exit_ip then b.same_exit=b.exit_ip==ip end end
 end
end
local function exit_addresses(proxy)
 local now=os.time()
 local launched=0
 for _,b in ipairs(proxy.bindings) do
  if b.up and b.deployed and b.health==true and not proxy.applying then
   local base=STATE.."/"..b.slot
   local pid=tonumber(read_line(base..".pid"))
   local port=tonumber(read_line(base..".health_port"))
   if pid and port and port>=13051 and port<=16500 then
    local path=PROBE_DIR.."/exit-"..b.slot
    local key=string.format("%d:%d:%s",pid,port,b.mac:gsub(":",""))
    local stamp,id,ip=(read_line(path) or ""):match("^(%d+) (%S+) (%S+)$")
    local age=stamp and now-tonumber(stamp)
    local valid=id==key
    local retry=valid and (ip=="failed" or ip=="pending") and age>=30
    if valid and (ip=="failed2" or (ip=="pending2" and (age<0 or age>=12))) then b.exit_status="查询失败"
    elseif valid and not retry and (ip=="failed" or (ip=="pending" and age>=12)) then b.exit_status="等待重试"
    elseif valid and ip=="pending2" then b.exit_status="查询中"
    elseif valid and ip=="pending" and age<12 then b.exit_status="查询中"
    elseif valid and ip:match("^%d+%.%d+%.%d+%.%d+$") then
     b.exit_ip=ip;b.exit_at=tonumber(stamp)
    else
     b.exit_status="查询中"
     if launched<2 then
      launched=launched+1
      local cmd=[=[
        exec 7>"$path.lock"
        flock -n 7 || exit 0
        suffix=""
        if [ -s "$path" ] && read -r stamp previous value <"$path" && [ "$previous" = "$key" ]; then
          case "$value" in failed|pending) [ "$(($(date +%s)-stamp))" -ge 30 ] || exit 0; suffix=2 ;; *) exit 0 ;; esac
        fi
        exec 8>"$pool/exit-a.lock"
        if ! flock -n 8; then exec 8>"$pool/exit-b.lock"; flock -n 8 || exit 0; fi
        set -- page
        . /usr/libexec/passwall-smart/probe-budget || exit 0
        same() { [ "$(cat "$base.pid")" = "$pid" ] && [ "$(cat "$base.health_port")" = "$port" ]; }
        same || exit 0
        save() { echo "$(date +%s) $key $1" >"$path.new" && mv "$path.new" "$path"; }
        save "pending$suffix" || exit 0
        ip="$(curl -q -4 -fsS --max-time 7 --max-filesize 64 --noproxy '' --proxy "socks5h://127.0.0.1:$port" https://api.ipify.org)" || ip=failed
        echo "$ip" | awk -F. 'NF!=4 || NR!=1 {exit 1} {for(i=1;i<=4;i++)if($i!~/^[0-9]+$/ || $i>255)exit 1}' || ip=failed
        [ "$ip" != failed ] || ip="failed$suffix"
        same && save "$ip"
      ]=]
      local args=string.format("path=%s; pool=%s; base=%s; pid=%d; port=%d; key=%s; ",path,PROBE_DIR,base,pid,port,key)
      require("luci.sys").call("("..args..cmd..") </dev/null >/dev/null 2>&1 &")
     end
    end
   end
  end
 end
end

function live_status()
  -- Reported as JSON rather than raised: a bare 500 tells the page nothing, and
  -- the reason is what makes a failure fixable.
  local ok, payload = pcall(function()
    -- how many new health probes this request may start (see cached_probe)
    TK_PROBE_BUDGET = 4
    local action=http.formvalue("view")
    if action=="remark" or action=="retest" or action=="clear_events" or action=="expiry" then
      local ctx=require("luci.dispatcher").context
      if http.getenv("REQUEST_METHOD")~="POST" or not ctx or not ctx.authtoken or ctx.authtoken~=http.formvalue("token") or session_user()~="root" then return {error="请用 root 登录后重试"} end
      local fs=require("nixio.fs")
      if action=="remark" then
        local id,name,mac,old=http.formvalue("id"),http.formvalue("name"),http.formvalue("mac"),http.formvalue("old")
        if type(id)~="string" or not id:match("^[%w_]+$") or type(name)~="string" or #name>96 or name:find("[%c<>]") or type(mac)~="string" or not mac:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") then return {error="请检查备注（最多 96 字节）"} end
        local pkg="passwall_smart"
        if fs.access(STATE.."/pending") or fs.access("/tmp/.uci/"..pkg) then return {error="配置正在修改，请稍后再试"} end
        local cur=require("uci").cursor()
        local row=cur:get_all(pkg,id)
        if not row or row[".type"]~="binding" or (row.name or "")~=old or ((row.mac or ""):upper()~=mac and (row.mac2 or ""):upper()~=mac) then return {error="绑定已变化，请刷新后再试"} end
        if name==old then return {ok=true} end
        local changed
        if name=="" then changed=cur:delete(pkg,id,"name") else changed=cur:set(pkg,id,"name",name) end
        if not changed or not cur:commit(pkg) then return {error="备注未能保存"} end
        return {ok=true}
      elseif action=="clear_events" then
        return {ok=not not fs.writefile("/var/run/tk-events/clear","1")}
      elseif action=="expiry" then
        local id=http.formvalue("id") or ""
        local date=http.formvalue("date") or ""
        if not id:match("^[%w_%-]+$") or require("luci.model.uci").cursor():get("passwall",id)~="nodes" then return {error="节点不存在"} end
        local path="/etc/tk-expiry/"..id
        if date=="" then fs.unlink(path);return {ok=not fs.access(path)} end
        local y,m,d=date:match("^(20%d%d)%-(%d%d)%-(%d%d)$")
        if not y or os.date("%Y-%m-%d",os.time({year=tonumber(y),month=tonumber(m),day=tonumber(d),hour=12}))~=date then return {error="日期无效"} end
        fs.mkdir("/etc/tk-expiry",448)
        return {ok=not not fs.writefile(path,date)}
      end
      local mac=http.formvalue("mac") or ""
      for _,b in ipairs(collect_proxy(true).bindings) do
        if b.mac==mac and b.up and b.deployed and not fs.access(STATE.."/pending") then
          local file=PROBE_DIR.."/health-"..b.slot
          local rc=os.execute("(flock -n 7 && rm -f "..file..") 7>"..file..".lock")
          return {ok=rc==0,error=rc~=0 and "正在检测，请稍候" or nil}
        end
      end
      return {error="尚无可检测的代理进程，请检查节点或重启此代理"}
    end
    if http.formvalue("view")=="events" then
      return {events=jsonc.parse(read_line("/var/run/tk-events/history") or "[]")}
    end
    if http.formvalue("view")=="assign" then
      local cur=require("luci.model.uci").cursor()
      local rows,nodes={},{}
      cur:foreach("passwall_smart","binding",function(b)
        rows[b[".name"]]={mac=b.mac or "",mac2=b.mac2 or "",node=b.node or "",name=b.name or ""}
      end)
      cur:foreach("passwall","nodes",function(n)
        if n.type=="Socks" or (n.type=="Xray" and n.protocol=="socks") then
          nodes[n[".name"]]=(n.address or "")..":"..(n.port or "").." "..(n.remarks or "")
        end
      end)
      return {rows=rows,nodes=nodes,relay=cur:get("passwall_smart","relay","preproxy_node") or ""}
    end
    if http.formvalue("view")=="guard" then
      local bound={}
      require("luci.model.uci").cursor():foreach("passwall_smart","binding",function(s)
        for _,m in ipairs({s.mac or "",s.mac2 or ""}) do
          if m:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") then bound[#bound+1]={mac=m} end
        end
      end)
      local summary=guard_summary(bound)
      return {error_code=summary.error,failed=summary.failed,pending=summary.pending,message=summary.message}
    end
    if http.formvalue("view") == "bindings" then
      return { proxy = collect_proxy(true) }
    end
    local c = read_numbers("/proc/stat") or {}
    local idle = (c[4] or 0) + (c[5] or 0)
    local total = 0
    for _, x in ipairs(c) do total = total + x end

    local wan_ok,wan=pcall(collect_wan)
    if not wan_ok then wan=nil end
    local rx, tx = net_totals(wan)

    local temp = (read_value("/sys/class/thermal/thermal_zone0/temp") or 0) / 1000
    if temp <= 0 then temp = (read_value("/sys/class/hwmon/hwmon0/temp1_input") or 0) / 1000 end

    local memt, mema = 0, 0
    local mf = io.open("/proc/meminfo", "r")
    if mf then
      for line in mf:lines() do
        local k, v = line:match("^(%w+):%s*(%d+)")
        if k == "MemTotal" then memt = tonumber(v) end
        if k == "MemAvailable" then mema = tonumber(v) end
      end
      mf:close()
    end

    local load = "0.00 0.00 0.00"
    local lf = io.open("/proc/loadavg", "r")
    if lf then
      load = (lf:read("*l") or ""):match("^([%d%.]+ %d+%.*[%d%.]* %d+%.*[%d%.]*)") or load
      lf:close()
    end

    local up_secs = 0
    local uf = io.open("/proc/uptime", "r")
    if uf then
      up_secs = tonumber((uf:read("*l") or ""):match("^([%d%.]+)")) or 0
      uf:close()
    end

    local client_list, associated, known, neighbors = {}, {}, {}, {}
    local good,wifi=pcall(collect_wifi,associated)
    if not good then wifi={} end
    local arp=io.open("/proc/net/arp","r")
    if arp then
      for line in arp:lines() do
        local ip,mac=line:match("^(%d+%.%d+%.%d+%.%d+)%s+%S+%s+0x2%s+(%x%x:%x%x:%x%x:%x%x:%x%x:%x%x)%s+%S+%s+br%-lan%s*$")
        if mac then neighbors[mac:lower()]=ip end
      end
      arp:close()
    end
    local cl = io.open("/tmp/dhcp.leases", "r")
    if cl then
      for line in cl:lines() do
        local expires, mac, ip, name = line:match("^(%S+)%s+(%S+)%s+(%S+)%s+(%S+)")
        if mac and not known[mac:lower()] and (expires=="0" or (tonumber(expires) or 0)>os.time()) then
          known[mac:lower()]=true
          client_list[#client_list + 1] = {
            mac = mac:upper(), ip = neighbors[mac:lower()] or ip, link=associated[mac:lower()] and "wifi" or neighbors[mac:lower()] and "arp" or "lease", name = (name ~= "*" and name) or "未命名设备",
          }
        end
      end
      cl:close()
    end
    for mac in pairs(associated) do neighbors[mac]=neighbors[mac] or "" end
    for mac,ip in pairs(neighbors) do
      if not known[mac] then client_list[#client_list+1]={name="未命名设备",mac=mac:upper(),ip=ip,link=associated[mac] and "wifi" or "arp"} end
    end
    table.sort(client_list, function(a, b) return a.name < b.name end)

    -- Raw counters on purpose: the page keeps the previous sample and derives
    -- the rates itself, so no request has to block on a sampling delay.
    local function guarded(fn, fallback)
      local ok2, res = pcall(fn)
      if ok2 and res ~= nil then return res end
      return fallback
    end

    return {
      cpu_idle = idle,
      cpu_total = total,
      rx = rx,
      tx = tx,
      temp = math.floor(temp + 0.5),
      mem = math.floor(((memt - mema) * 100 / math.max(memt, 1)) + 0.5),
      memused = math.floor((memt - mema) / 1024),
      memtotal = math.floor(memt / 1024),
      live_rates=http.formvalue("live")=="1" and guarded(function() return live_rates(client_list,up_secs) end,{}) or nil,
      insights=guarded(function()
        local r=jsonc.parse(read_line("/var/run/tk-events/insights") or "{}")
        if r.at and up_secs-r.at>=0 and up_secs-r.at<20 then return r end
        return {}
      end,{}),
      sample_time=up_secs, stations=associated,last_seen=guarded(function() return jsonc.parse(read_line("/var/run/tk-events/seen") or "{}") end,{}),
      connections=tonumber(read_line("/proc/sys/net/netfilter/nf_conntrack_count")),
      uptime = math.floor(up_secs),
      load = load,
      events = guarded(function()
        local list=jsonc.parse(read_line("/var/run/tk-events/history") or "[]")
        local recent={}
        for i=1,math.min(5,#list) do recent[i]=list[i] end
        return recent
      end, {}),
      clients = #client_list,
      client_list = client_list,
      wan = wan,
      wifi = wifi,
      proxy = guarded(function()
        local proxy=collect_proxy()
        proxy.applying=not not require("nixio.fs").access(STATE.."/pending")
        proxy.can_restart=session_user()=="root"
        if proxy.can_restart then exit_addresses(proxy);pcall(compare_exit,proxy,wan) end
        return proxy
      end, nil),
      traffic = guarded(function()
        local wanted={}
        for _,item in ipairs(client_list) do wanted[#wanted+1]=item end
        require("luci.model.uci").cursor():foreach("passwall_smart","binding",function(b)
          for _,m in ipairs({b.mac or "",b.mac2 or ""}) do if #m==17 then wanted[#wanted+1]={mac=m} end end
        end)
        return collect_traffic(wanted)
      end, {}),
    }
  end)

  -- http.write_json is not provided by the bridge in this image; the
  -- controllers that do emit JSON here serialise explicitly and call write().
  http.prepare_content("application/json")
  if ok then
    http.write(jsonc.stringify(payload))
  else
    http.write(jsonc.stringify({ error = tostring(payload) }))
  end
end

-- Changing the WiFi name and password used to mean LuCI's own wireless page, and
-- that page cannot be used by the operator account at all: its saves go through
-- uci add/delete, which rpcd denies for every session that is not root, so 添加
-- and 保存 fail with "RPC call to uci/delete failed with error -32002: Access
-- denied" (and the radio labels fall back to placeholders). This endpoint does
-- the same job server-side, where no session ACL applies.
local function gsm_section()
  local cursor, found = require("luci.model.uci").cursor(), nil
  cursor:foreach("wireless", "wifi-iface", function(iface)
    if iface.mode == "ap" and iface.device == "radio1" then found = iface[".name"] end
  end)
  return found
end

function wifi_settings()
  -- Defined here rather than relying on the file-level helper: this controller is
  -- past Lua's 200-local limit, so an older local can silently read as nil.
  local function trim(s) return (s:gsub("%s+", ""):gsub("%s+$", "")) end
  local dispatcher = require "luci.dispatcher"
  local back = dispatcher.build_url("admin", "wifi")
  local message

  if http.getenv("REQUEST_METHOD") ~= "POST" then
    http.redirect(back)
    return
  end

  local token = dispatcher.context and dispatcher.context.authtoken
  local section = gsm_section()
  if not token or http.formvalue("token") ~= token then
    message = "会话校验失败，请刷新页面后重试"
  elseif not section then
    message = "没有找到 5G 的无线接口，未做修改"
  else
    local ssid = trim(http.formvalue("ssid") or "")
    local encryption = http.formvalue("encryption") or "none"
    local key = http.formvalue("key") or ""
    if #ssid < 1 or #ssid > 32 or ssid:find("[%z\1-\31]") then
      message = "名称需要 1-32 个字符，且不能包含控制字符"
    elseif encryption ~= "none" and encryption ~= "psk2" then
      message = "加密方式不支持"
    elseif encryption == "psk2" and (#key < 8 or #key > 63) then
      message = "密码需要 8-63 个字符"
    else
      local cursor = require("luci.model.uci").cursor()
      cursor:set("wireless", section, "ssid", ssid)
      if encryption == "none" then
        cursor:set("wireless", section, "encryption", "none")
        cursor:delete("wireless", section, "key")
      else
        cursor:set("wireless", section, "encryption", "psk2")
        cursor:set("wireless", section, "key", key)
      end
      cursor:commit("wireless")
      require("luci.sys").call("/sbin/wifi reload >/dev/null 2>&1")
      message = "已保存：" .. ssid .. "（" ..
        (encryption == "none" and "无密码" or "WPA2 密码") .. "），无线正在重启，几秒后生效"
    end
  end

  local f = io.open("/tmp/tk-wifi-result", "w")
  if f then f:write(message) f:close() end
  http.redirect(back)
end

-- Changing the LAN address in LuCI's own interface editor is a trap: its address
-- field is an "add another address" box, so a typed value is silently dropped
-- unless the plus button next to it is pressed. The save still reports success and
-- still reloads the network - which drops the operator's own connection - so it
-- looks like the address was rejected. This does it in one field instead, and
-- /etc/init.d/tk-wifi-default keeps 10.5.0.1 as a rescue address, so a mistake can
-- never lock anyone out of the unit.
function lan_settings()
  local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
  local dispatcher = require "luci.dispatcher"
  local back = dispatcher.build_url("admin", "wifi")
  if http.getenv("REQUEST_METHOD") ~= "POST" then
    http.redirect(back)
    return
  end

  local token = dispatcher.context and dispatcher.context.authtoken
  local message
  if not token or http.formvalue("token") ~= token then
    message = "会话校验失败，请刷新页面后重试"
  else
    local address = trim(http.formvalue("address") or "")
    local ip, prefix = address:match("^(%d+%.%d+%.%d+%.%d+)/?(%d*)$")
    prefix = tonumber(prefix) or 24
    local ok = ip ~= nil and ip ~= "0.0.0.0"
    if ok then
      for part in ip:gmatch("%d+") do
        if tonumber(part) > 255 then ok = false end
      end
    end
    if not ok or prefix < 8 or prefix > 32 then
      message = "请填写合法的 IPv4 地址，例如 192.168.21.1（可带 /24，不写默认 /24）"
    else
      local cursor = require("luci.model.uci").cursor()
      cursor:set("network", "lan", "ipaddr", ip .. "/" .. prefix)
      cursor:commit("network")
      -- Put the rescue address back at once rather than waiting for the trigger.
      require("luci.sys").call("/etc/init.d/tk-wifi-default start >/dev/null 2>&1")
      message = "已把后台地址改为 " .. ip .. "/" .. prefix ..
        "。请用 http://" .. ip .. " 打开后台；10.5.0.1 作为救援地址会一直保留。"
    end
  end

  local f = io.open("/tmp/tk-lan-result", "w")
  if f then f:write(message) f:close() end
  http.redirect(back)
end

-- ── 系统升级 ────────────────────────────────────────────────────────────────
-- 上传升级包或固件、从网址升级、恢复出厂设置。
--
-- 这里的每一步都是 root 权限的操作：装包（opkg）、刷机（sysupgrade）、清空整机
-- （firstboot）。所以每个端点都当场校验两件事：当前会话属于 root、请求带着本会话
-- 的 token。页面虽然对其它账号只显示一句提示，但那只是外观，这里才是闸门。
--
-- 写成模块函数（和 set_password 一样）而不是文件级 local：这个控制器踩过一次
-- "先前的 local 读成 nil" 的坑，升级页不能成为弄坏其它页面的那一处。

-- 所有端点统一的 JSON 回话方式（这个镜像里 http.write_json 不可用）。
function tk_upgrade_reply(tbl)
  local http = require "luci.http"
  local jsonc = require "luci.jsonc"
  http.prepare_content("application/json")
  http.write(jsonc.stringify(tbl))
end

-- 分片落的临时文件（/tmp 是内存盘，重启即清）
local function tk_upgrade_path(kind)
  if kind == "ipk" then return "/tmp/tk-upgrade-upload.ipk" end
  if kind == "firmware" then return "/tmp/tk-upgrade-upload.bin" end
  if kind == "backup" then return "/tmp/tk-backup-upload.tar.gz" end
  return nil
end

function tk_upgrade_size(path)
  local fh = io.open(path, "rb")
  if not fh then return 0 end
  local n = fh:seek("end")
  fh:close()
  return n or 0
end

function tk_upgrade_run(cmd)
  local p = io.popen(cmd .. " 2>&1")
  local body = p and p:read("*a") or ""
  if p then p:close() end
  return body
end

local function firmware_check(path)
  local code = require("luci.sys").call("sysupgrade -T " .. path .. " >/tmp/tk-upgrade-verify.log 2>&1")
  local f = io.open("/tmp/tk-upgrade-verify.log", "r")
  local detail = f and f:read("*a") or ""
  if f then f:close() end
  return code == 0, detail:sub(1, 1600)
end

-- 当前已安装的升级包版本，直接读 opkg 的数据库（不启动进程）
function tk_upgrade_installed()
  local version = ""
  local sf = io.open("/usr/lib/opkg/status", "r")
  if sf then
    local block = ""
    local function harvest()
      if block:find("Package: luci-app-passwall-phone-binding", 1, true) then
        version = block:match("Version: ([^\r\n]*)") or version
      end
    end
    for line in sf:lines() do
      if line == "" then harvest() block = "" else block = block .. line .. "\n" end
    end
    harvest()
    sf:close()
  end
  if version == "" then
    -- 刷机进去的设备里这个包不是"安装"的，而是 overlay 直接放进镜像，
    -- opkg 数据库里没有它 —— 所以还有一份随固件走的版本标记。
    local mf = io.open("/usr/share/tk-crossborder/version", "r")
    if mf then
      version = ((mf:read("*l") or ""):gsub("%s", ""))
      mf:close()
    end
  end
  return version
end

-- 版本信息。这一条不要求 root：页面需要先知道"你是谁"，才能决定显示提示还是
-- 显示可操作的卡片；它只是读版本号和剩余内存，没有任何副作用。
function upgrade_info()
  local http = require "luci.http"
  local jsonc = require "luci.jsonc"
  local me = session_user()
  local info = {
    user = me or "",
    is_root = (me == "root"),
    firmware = { dist = "", release = "", revision = "" },
    package = { name = "luci-app-passwall-phone-binding", version = tk_upgrade_installed() },
    tmp_free = 0,
    manifest = "",
    last_install = "",
  }
  if me == "root" then
    local boot = io.open("/proc/sys/kernel/random/boot_id", "r")
    info.boot_id = boot and boot:read("*l") or ""
    if boot then boot:close() end
    local result = io.open("/tmp/tk-upgrade-flash.exit", "r")
    info.flash_exit = result and tonumber(result:read("*l")) or nil
    if result then result:close() end
    local log = io.open("/tmp/tk-upgrade-flash.log", "r")
    info.flash_log = log and (log:read("*a") or ""):sub(-1600) or ""
    if log then log:close() end
  end

  local f = io.open("/etc/openwrt_release", "r")
  if f then
    local body = f:read("*a") or ""
    f:close()
    info.firmware.dist = body:match("DISTRIB_ID='([^']*)'") or ""
    info.firmware.release = body:match("DISTRIB_RELEASE='([^']*)'") or ""
    info.firmware.revision = body:match("DISTRIB_REVISION='([^']*)'") or ""
  end

  info.manifest = require("luci.model.uci").cursor():get("passwall_smart", "upgrade", "manifest") or ""

  local line = tk_upgrade_run("df -k /tmp 2>/dev/null | tail -1")
  info.tmp_free = tonumber(line:match("%s(%d+)%s+%d+%%")) or 0

  -- 上一次装包的结果，刷新后显示给操作员看
  local lf = io.open("/tmp/tk-upgrade-install.log", "r")
  if lf then
    info.last_install = (lf:read("*a") or ""):sub(-1200)
    lf:close()
  end

  http.prepare_content("application/json")
  http.write(jsonc.stringify(info))
end

-- 收一个分片。分片以 base64 放在普通表单字段里（这套栈里 formvalue 最可靠），
-- 按 offset 顺序落盘；reset=1 表示从头开始。落盘位置必须等于已有长度，所以乱序
-- 或重发会被拒绝，而不是写坏文件。
function upgrade_chunk()
  local http = require "luci.http"
  local dispatcher = require "luci.dispatcher"
  if session_user() ~= "root" then tk_upgrade_reply({ error = "只有操作员（root）账号可以升级" }) return end
  local token = dispatcher.context and dispatcher.context.authtoken
  if not token or http.formvalue("token") ~= token then
    tk_upgrade_reply({ error = "会话校验失败，请刷新页面后重试" })
    return
  end

  local path = tk_upgrade_path(http.formvalue("kind") or "")
  if not path then tk_upgrade_reply({ error = "未知的升级类型" }) return end

  if http.formvalue("reset") == "1" then os.remove(path) end
  local have = tk_upgrade_size(path)
  local offset = tonumber(http.formvalue("offset") or "") or 0
  if offset ~= have then
    tk_upgrade_reply({ error = "分片顺序不对（已有 " .. have .. " 字节，收到的是第 " .. offset .. " 字节）", received = have })
    return
  end

  local data = http.formvalue("data") or ""
  local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
  local value = {}
  for i = 1, #alphabet do value[alphabet:sub(i, i)] = i - 1 end

  local out, piece = {}, {}
  for i = 1, #data, 4 do
    local a = value[data:sub(i, i)]
    local b = value[data:sub(i + 1, i + 1)]
    local c = value[data:sub(i + 2, i + 2)]
    local d = value[data:sub(i + 3, i + 3)]
    if not a or not b then break end
    piece[#piece + 1] = string.char(a * 4 + math.floor(b / 16))
    if c then piece[#piece + 1] = string.char((b % 16) * 16 + math.floor(c / 4)) end
    if d then piece[#piece + 1] = string.char((c % 4) * 64 + d) end
    if #piece >= 8192 then out[#out + 1] = table.concat(piece) piece = {} end
  end
  if #piece > 0 then out[#out + 1] = table.concat(piece) end
  local raw = table.concat(out)

  if have + #raw > 96 * 1024 * 1024 then
    os.remove(path)
    tk_upgrade_reply({ error = "文件超过 96MB，已丢弃" })
    return
  end

  local fh = io.open(path, "ab")
  if not fh then tk_upgrade_reply({ error = "无法写入临时文件（内存不足？）" }) return end
  fh:write(raw)
  fh:close()
  tk_upgrade_reply({ received = have + #raw })
end

-- 校验：算 sha256（给了预期值就比对）；固件再用 sysupgrade -T 做机型校验。
-- -T 只读镜像、不写入，所以「上传并校验」这个按钮本身是安全的。
function upgrade_verify()
  local http = require "luci.http"
  local dispatcher = require "luci.dispatcher"
  if session_user() ~= "root" then tk_upgrade_reply({ error = "只有操作员（root）账号可以升级" }) return end
  local token = dispatcher.context and dispatcher.context.authtoken
  if not token or http.formvalue("token") ~= token then
    tk_upgrade_reply({ error = "会话校验失败，请刷新页面后重试" })
    return
  end

  local kind = http.formvalue("kind") or ""
  local path = tk_upgrade_path(kind)
  if not path then tk_upgrade_reply({ error = "未知的升级类型" }) return end

  local size = tk_upgrade_size(path)
  if size == 0 then tk_upgrade_reply({ error = "还没有上传文件" }) return end

  local reply = { size = size, sha256 = (tk_upgrade_run("sha256sum " .. path):match("^(%x+)") or "") }
  local want = (http.formvalue("sha256") or ""):lower():gsub("%s", "")
  if #want == 64 then reply.sha_match = (want == reply.sha256:lower()) end

  if kind == "firmware" then
    reply.valid, reply.detail = firmware_check(path)
  else
    -- 升级包的身份：把包解到临时目录里读 control。busybox 的 tar 不支持从
    -- 管道里读嵌套的 control.tar.gz（报 invalid magic），解到目录反而可靠。
    local dir = "/tmp/tk-upgrade-ctl"
    tk_upgrade_run("rm -rf " .. dir .. "; mkdir -p " .. dir)
    tk_upgrade_run("tar -xzf " .. path .. " -C " .. dir)
    tk_upgrade_run("tar -xzf " .. dir .. "/control.tar.gz -C " .. dir)
    local control = ""
    local cf = io.open(dir .. "/control", "r")
    if cf then control = cf:read("*a") or "" cf:close() end
    tk_upgrade_run("rm -rf " .. dir)
    reply.pkg = control:match("Package: ([^\r\n]*)") or ""
    reply.version = control:match("Version: ([^\r\n]*)") or ""
    reply.valid = (reply.pkg == "luci-app-passwall-phone-binding")
    if not reply.valid then
      reply.detail = "包里写的包名是「" .. (reply.pkg ~= "" and reply.pkg or "读不出来") .. "」，不是本产品的升级包。"
    end
  end

  tk_upgrade_reply(reply)
end

-- 装包 / 刷机。IPK 直接装（包的 postinst 会重启 web 服务，页面刷一下就是新版）；
-- 固件是先回话、再在后台刷 —— 刷机和重启会掐断这条连接，所以命令放到后台，由
-- 页面自己盯着路由器回来。
function upgrade_apply()
  local http = require "luci.http"
  local dispatcher = require "luci.dispatcher"
  if session_user() ~= "root" then tk_upgrade_reply({ error = "只有操作员（root）账号可以升级" }) return end
  local token = dispatcher.context and dispatcher.context.authtoken
  if not token or http.formvalue("token") ~= token then
    tk_upgrade_reply({ error = "会话校验失败，请刷新页面后重试" })
    return
  end

  local kind = http.formvalue("kind") or ""
  local path = tk_upgrade_path(kind)
  if not path then tk_upgrade_reply({ error = "未知的升级类型" }) return end
  if tk_upgrade_size(path) == 0 then tk_upgrade_reply({ error = "还没有上传文件" }) return end

  if kind == "ipk" then
    -- 先回话、再安装：包的 postinst 会重启 nginx/uwsgi，这条连接会被它掐断，
    -- 那样操作员看到的是"网络错误"而不是安装结果。日志写到文件，页面刷新后
    -- 从 tk_upgrade_info 里把结果读出来。
    -- 先试普通安装：opkg 会把它当作"升级"，包的 prerm 认得这种情况、不会把正在跑的
    -- 部署拆掉；只有版本号相同时 opkg 才拒绝，那时再用 --force-reinstall 覆盖安装。
    require("luci.sys").call("(sleep 1; opkg install " .. path ..
      " || opkg install --force-reinstall " .. path .. ") >/tmp/tk-upgrade-install.log 2>&1 &")
    tk_upgrade_reply({ ok = true, kind = "ipk", log = "已开始安装，页面会在几秒后自动刷新。" })
  elseif kind == "firmware" then
    if require("luci.sys").call("pidof sysupgrade >/dev/null") == 0 then
      tk_upgrade_reply({ error = "已有固件升级任务正在执行，请等待完成。" })
      return
    end
    local valid, detail = firmware_check(path)
    if not valid then
      tk_upgrade_reply({ error = "镜像校验失败，已中止：" .. detail })
      return
    end
    if require("luci.sys").call("mkdir /tmp/tk-upgrade-flash.lock 2>/dev/null") ~= 0 then
      tk_upgrade_reply({ error = "升级任务已提交，请等待完成或检查升级日志。" })
      return
    end
    os.remove("/tmp/tk-upgrade-flash.exit")
    local keep = http.formvalue("keep") ~= "0"
    local cmd = "sysupgrade " .. (keep and "" or "-n ") .. path
    require("luci.sys").call("(trap 'rmdir /tmp/tk-upgrade-flash.lock' EXIT; sleep 2; " .. cmd ..
      "; result=$?; printf '%s\\n' \"$result\" >/tmp/tk-upgrade-flash.exit; exit \"$result\") </dev/null >/tmp/tk-upgrade-flash.log 2>&1 &")
    local boot = io.open("/proc/sys/kernel/random/boot_id", "r")
    local boot_id = boot and boot:read("*l") or ""
    if boot then boot:close() end
    tk_upgrade_reply({ ok = true, kind = "firmware", keep = keep, boot_id = boot_id })
  else
    tk_upgrade_reply({ error = "此类型不能用于刷写固件" })
  end
end

-- 从网址升级：路由器自己去下载，客户不用把文件传上来。只收 http/https。
function upgrade_url()
  local http = require "luci.http"
  local dispatcher = require "luci.dispatcher"
  if session_user() ~= "root" then tk_upgrade_reply({ error = "只有操作员（root）账号可以升级" }) return end
  local token = dispatcher.context and dispatcher.context.authtoken
  if not token or http.formvalue("token") ~= token then
    tk_upgrade_reply({ error = "会话校验失败，请刷新页面后重试" })
    return
  end

  local url = (http.formvalue("url") or ""):gsub("[\r\n\t ]", "")
  local path = tk_upgrade_path(http.formvalue("kind") or "ipk")
  if not path then tk_upgrade_reply({ error = "未知的升级类型" }) return end
  if not url:match("^https?://") or url:find("[^%w%.%-_/%:%?=&%%+~#@,;!%$%*'%(%)%[%]]") then
    tk_upgrade_reply({ error = "地址不合法，只支持 http/https（不要带引号或空格）" })
    return
  end

  os.remove(path)
  local log = tk_upgrade_run("curl -4 -L --connect-timeout 10 --max-time 900 -sS -o " .. path .. " '" .. url .. "'")
  local size = tk_upgrade_size(path)
  local sha = (tk_upgrade_run("sha256sum " .. path):match("^(%x+)") or "")

  tk_upgrade_reply({
    ok = size > 0,
    size = size,
    sha256 = sha,
    version_expected = (http.formvalue("version") or ""),
    log = (log .. "  ·  " .. size .. " 字节"):sub(1, 400),
  })
end

-- 读更新清单：把一个纯文本清单抓回来解析，并和当前已装版本比对。清单地址会被
-- 记到 uci 里，下次打开页面自动填上。
function upgrade_manifest()
  local http = require "luci.http"
  local dispatcher = require "luci.dispatcher"
  if session_user() ~= "root" then tk_upgrade_reply({ error = "只有操作员（root）账号可以升级" }) return end
  local token = dispatcher.context and dispatcher.context.authtoken
  if not token or http.formvalue("token") ~= token then
    tk_upgrade_reply({ error = "会话校验失败，请刷新页面后重试" })
    return
  end

  local url = (http.formvalue("url") or ""):gsub("[\r\n\t ]", "")
  local cursor = require("luci.model.uci").cursor()
  if url ~= "" then
    if not url:match("^https?://") or url:find("[^%w%.%-_/%:%?=&%%+~#@,;!%$%*'%(%)%[%]]") then
      tk_upgrade_reply({ error = "清单地址不合法，只支持 http/https" })
      return
    end
    if not cursor:get("passwall_smart", "upgrade") then
      cursor:set("passwall_smart", "upgrade", "upgrade")
    end
    cursor:set("passwall_smart", "upgrade", "manifest", url)
    cursor:commit("passwall_smart")
  else
    url = cursor:get("passwall_smart", "upgrade", "manifest") or ""
  end

  local current = tk_upgrade_installed()
  if url == "" then
    tk_upgrade_reply({ current = current, version = "", notes = "", error = "还没有填更新清单地址" })
    return
  end

  local body = tk_upgrade_run("curl -4 -L --connect-timeout 10 --max-time 60 -sS '" .. url .. "'")
  local version = body:match("version:%s*([^\r\n]*)")
  local reply = {
    current = current,
    version = version or "",
    ipk = body:match("ipk:%s*([^\r\n]*)") or "",
    sha256 = body:match("sha256:%s*([^\r\n]*)") or "",
    notes = body:match("notes:%s*([^\r\n]*)") or "",
    manifest_raw = body:sub(1, 600),
  }
  reply.update_available = (version ~= nil and version ~= "" and version ~= current) and true or false
  tk_upgrade_reply(reply)
end

-- 恢复出厂设置：firstboot 清空 overlay（绑定、节点、密码、后台地址），然后重启，
-- 设备回到镜像里的出厂状态。要求显式传入 confirm=RESET。
function upgrade_reset()
  local http = require "luci.http"
  local dispatcher = require "luci.dispatcher"
  if session_user() ~= "root" then tk_upgrade_reply({ error = "只有操作员（root）账号可以恢复出厂" }) return end
  local token = dispatcher.context and dispatcher.context.authtoken
  if not token or http.formvalue("token") ~= token then
    tk_upgrade_reply({ error = "会话校验失败，请刷新页面后重试" })
    return
  end
  if (http.formvalue("confirm") or ""):upper() ~= "RESET" then
    tk_upgrade_reply({ error = "需要输入 RESET 才能执行" })
    return
  end
  require("luci.sys").call("(sleep 2; firstboot -y; reboot) >/tmp/tk-factory-reset.log 2>&1 &")
  tk_upgrade_reply({ ok = true })
end

-- ───────────────────────── 备份 / 恢复 ─────────────────────────
-- 把绑定与节点的全部载体（passwall / passwall_smart / dhcp 三份配置 + 引擎槽位
-- 配置）打包给浏览器下载；恢复时上传同一格式的包，先自动留一份当前状态到
-- /root，再校验、覆盖、提交并重新部署。槽位配置是"被删节点参数"的唯一来源，
-- 所以它必须和配置一起进备份。

local tk_backup_members = {
  "etc/config/passwall",
  "etc/config/passwall_smart",
  "etc/config/dhcp",
}

function tk_backup_download()
  local http = require "luci.http"
  if session_user() ~= "root" then
    http.status(403, "Forbidden")
    return
  end
  local stamp = os.date("%Y%m%d-%H%M%S")
  local path = "/tmp/tk-backup-export.tar.gz"
  os.remove(path)
  -- busybox tar cannot append to a compressed archive, so every member goes in
  -- this one invocation (a two-step create-then-append loses the slot configs).
  os.execute("tar -czf " .. path .. " -C / " ..
    table.concat(tk_backup_members, " ") ..
    " etc/passwall-smart/incremental 2>/dev/null")
  local fh = io.open(path, "rb")
  if not fh then
    http.status(500, "Internal Server Error")
    return
  end
  http.prepare_content("application/gzip")
  http.header("Content-Disposition", "attachment; filename=\"TK-backup-" .. stamp .. ".tar.gz\"")
  while true do
    local chunk = fh:read(8192)
    if not chunk or #chunk == 0 then break end
    http.write(chunk)
  end
  fh:close()
end

function tk_backup_restore()
  local http = require "luci.http"
  local dispatcher = require "luci.dispatcher"
  if session_user() ~= "root" then tk_upgrade_reply({ error = "只有操作员（root）账号可以恢复备份" }) return end
  local token = dispatcher.context and dispatcher.context.authtoken
  if not token or http.formvalue("token") ~= token then
    tk_upgrade_reply({ error = "会话校验失败，请刷新页面后重试" })
    return
  end

  local path = tk_upgrade_path("backup")
  local size = tk_upgrade_size(path)
  if size == 0 then tk_upgrade_reply({ error = "还没有上传备份文件" }) return end

  -- 包里只允许出现这三份配置和引擎槽位配置；多一个文件都拒绝，防止借"恢复"
  -- 之名写入任意路径。
  local listing = tk_upgrade_run("tar -tzf " .. path .. " 2>&1")
  local allow = {}
  for _, member in ipairs(tk_backup_members) do allow[member] = true end
  local slots = 0
  for line in listing:gmatch("[^\r\n]+") do
    local f = (line:gsub("^%./", ""):gsub("/$", ""))
    if f ~= "" and f ~= "etc/passwall-smart/incremental" then
      if allow[f] or f:match("^etc/passwall%-smart/incremental/binding%-%d+%.json$") then
        if f:match("incremental") then slots = slots + 1 end
      else
        tk_upgrade_reply({ error = "备份里有不允许的文件：" .. f })
        return
      end
    end
  end

  -- 覆盖前把当前状态留一份到 /root（内存盘重启即清，所以也在回复里报给操作员）
  local stamp = os.date("%Y%m%d-%H%M%S")
  local auto = "/root/tk-backup-auto-" .. stamp
  os.execute("mkdir -p " .. auto ..
    "; cp /etc/config/passwall /etc/config/passwall_smart /etc/config/dhcp " .. auto .. "/ 2>/dev/null" ..
    "; cp -r /etc/passwall-smart/incremental " .. auto .. "/incremental 2>/dev/null")

  os.execute("rm -rf /tmp/tk-restore; mkdir -p /tmp/tk-restore")
  os.execute("tar -xzf " .. path .. " -C /tmp/tk-restore 2>&1")
  for _, member in ipairs(tk_backup_members) do
    os.execute("cp /tmp/tk-restore/" .. member .. " /" .. member)
  end
  os.execute("rm -rf /etc/passwall-smart/incremental; cp -r /tmp/tk-restore/etc/passwall-smart/incremental /etc/passwall-smart/")

  -- 提交并重新部署：杀开关先武装，apply 在后台把每个槽位按恢复的配置重建
  os.execute("uci commit passwall; uci commit passwall_smart; uci commit dhcp" ..
    "; /etc/init.d/dnsmasq restart >/dev/null 2>&1" ..
    "; /usr/libexec/passwall-smart/wifi-killswitch >/tmp/passwall-smart-wifi-killswitch.log 2>&1" ..
    "; rm -f /var/run/passwall-smart-incremental/config.hash" ..
    "; ( /usr/libexec/passwall-smart/incremental-apply ) >/tmp/passwall-smart-incremental-apply.log 2>&1 &")

  tk_upgrade_reply({
    ok = true,
    restored = tk_backup_members,
    slot_configs = slots,
    auto_backup = auto,
  })
end


function rust_status()
  local output = sys.exec("/usr/bin/curl -q -fsS --noproxy '*' --max-time 2 http://127.0.0.1:17626/api/status 2>/dev/null")
  local ok, snapshot = pcall(jsonc.parse, output)
  http.header("Cache-Control", "no-store")
  http.prepare_content("application/json")
  if not ok or type(snapshot) ~= "table" or type(snapshot.deploymentLimit) ~= "number" then
    http.status(503, "Service Unavailable")
    http.write("{}")
    return
  end
  http.write(jsonc.stringify({ deploymentLimit = snapshot.deploymentLimit, detectionLimit = snapshot.detectionLimit, memoryProtection = snapshot.memoryProtection, runtime = snapshot.runtime, traffic = snapshot.traffic }))
end

function rust_status_events()
  local pipe = io.popen("/usr/bin/curl -q -fsSN --noproxy '*' --max-time 13 http://127.0.0.1:17626/api/status/events 2>/dev/null", "r")
  if not pipe then
    http.status(503, "Service Unavailable")
    return
  end
  local ok, err = pcall(function()
    http.header("Cache-Control", "no-store")
    http.header("X-Accel-Buffering", "no")
    http.prepare_content("text/event-stream")
    http.write("retry: 2000\n\n")
    local event, data
    for line in pipe:lines() do
      if line == "" then
        if event == "status" and data then
          local parsed, snapshot = pcall(jsonc.parse, data)
          if parsed and type(snapshot) == "table" and type(snapshot.deploymentLimit) == "number" then
            http.write("event: status\ndata: " ..
              jsonc.stringify({ deploymentLimit = snapshot.deploymentLimit, detectionLimit = snapshot.detectionLimit, memoryProtection = snapshot.memoryProtection, runtime = snapshot.runtime, traffic = snapshot.traffic }) .. "\n\n")
          end
        elseif event == "unavailable" then
          http.write("event: unavailable\ndata: {}\n\n")
        end
        event, data = nil, nil
      else
        event = line:match("^event: ([a-z]+)$") or event
        data = line:match("^data: (.+)$") or data
      end
    end
  end)
  pipe:close()
  if not ok then error(err) end
end

function rust_binding_summary()
  local raw = sys.exec("/usr/libexec/passwall-smart/tk-deployment-budget bindings-check 2>/dev/null")
  local ok, summary = pcall(jsonc.parse, raw)
  http.header("Cache-Control", "no-store")
  http.prepare_content("application/json")
  if not ok or type(summary) ~= "table" or type(summary.boundRules) ~= "number" then
    http.status(503, "Service Unavailable")
    http.write("{}")
    return
  end
  local inventory = type(summary.nodeInventory) == "table" and summary.nodeInventory or {}
  for i, item in ipairs(inventory) do
    if item.id == "simpleshunt" and item.protocol == "_shunt" then
      table.remove(summary.nodeInventory, i)
      for j, option in ipairs(summary.nodes or {}) do
        if option.id == item.id then
          table.remove(summary.nodes, j)
          break
        end
      end
      break
    end
  end
  http.write(jsonc.stringify(summary))
end
