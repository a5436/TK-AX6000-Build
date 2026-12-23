-- Two independent base-chain pairs. Only the per-device proxy uses prerouting;
-- neither guard needs to know a proxy port, address, PID or health state.
local json = require "luci.jsonc"
local mode = arg[1] or "apply"
local dir = "/var/run/tk-guard"
local snapshot = "/etc/tk-bound-macs"
local reserve = "/etc/tk-bound-reserve"
local runtime = dir .. "/active"
local status = dir .. "/status"
local fragment = dir .. "/bound.nft"
local pending = dir .. "/drain"
local primary = "passwall_smart_wifi_killswitch"
local function read(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local s = f:read("*a")
  f:close()
  return s
end
local function put(path, data)
  if read(path) == data then return true end
  local temp = path .. ".new"
  local f = io.open(temp, "w")
  if not f then return false end
  local ok = f:write(data)
  local closed = f:close()
  if ok and closed and os.rename(temp, path) then return true end
  os.remove(temp)
  return false
end
local function capture(cmd)
  -- Lua 5.1 pclose does not reliably return the child's exit status.
  local p = io.popen("(" .. cmd .. ") 2>/dev/null && printf '\\n__ok__'")
  if not p then return nil end
  local result = p:read("*a")
  p:close()
  return result and result:match("^(.*)\n__ok__$")
end
local function mac(s)
  return type(s) == "string" and s:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") and s:lower()
end
local function iface(s)
  return type(s) == "string" and #s <= 15 and s:match("^[%w_.%-]+$")
end
local function sorted(set)
  local a = {}
  for m in pairs(set) do a[#a+1] = m end
  table.sort(a)
  return a
end
local function encode(lan, set)
  local a = sorted(set)
  return lan .. " " .. #a .. "\n" .. table.concat(a, "\n") .. "\n"
end
local function decode(s)
  local lan, count, rest = (s or ""):match("^(%S+) (%d+)\n(.*)$")
  if not iface(lan) then return end
  local set = {}
  for m in rest:gmatch("%S+") do
    if not mac(m) then return end
    set[mac(m)] = true
  end
  if encode(lan, set) == s then return lan, set end
end
-- The second file and the boot-local copy detect even same-length damage.
local function seal(data)
  local n = 0
  for i=1,#data do n = (n*131 + data:byte(i)) % 2147483647 end
  return tostring(n) .. "\n" .. data
end
local function unpack_copy(s)
  local data = (s or ""):match("^%d+\n(.*)$")
  if data and seal(data) == s then return decode(data) end
end
local function uptime()
  return math.floor(tonumber((read("/proc/uptime") or ""):match("^[%d.]+")) or 0)
end
local function config()
  -- Ignore staged LuCI edits. A partial read, missing package or bad address
  -- must never be interpreted as the operator clearing a binding.
  local c = require("uci").cursor("/etc/config", dir .. "/uci")
  assert(c:load("passwall_smart") and c:get("passwall_smart","relay") == "relay")
  local lan = c:get("network","lan","device")
  assert(iface(lan))
  local set = {}
  local sections = assert(c:get_all("passwall_smart"))
  for _, b in pairs(sections) do
    if b[".type"] == "binding" then
      for _, key in ipairs({"mac", "mac2"}) do
        local value = b[key]
        if value and value ~= "" then set[assert(mac(value))] = true end
      end
    end
  end
  return lan, set, c:get("passwall_smart","relay","tk_guard_edit")
end

local function policy(lan, set, backup)
  local priority = backup and -6 or -5
  local chain = backup and {"tk_bound_forward","tk_bound_input"} or {"wifi_fail_closed","wifi_no_local_dns"}
  local rules = {}
  for i, hook in ipairs({"forward","input"}) do
    rules[#rules+1] = "chain " .. chain[i] .. " {"
    rules[#rules+1] = "type filter hook " .. hook .. " priority " .. priority .. "; policy accept;"
    if next(set) then
      local a = sorted(set)
      local members = #a == 1 and a[1] or ("{ " .. table.concat(a, ", ") .. " }")
      local match = 'iifname "' .. lan .. '" ether saddr ' .. members
      if i == 1 then
        rules[#rules+1] = match .. ' oifname != "' .. lan .. '" counter drop'
      else
        for _, proto in ipairs({"tcp","udp"}) do
          rules[#rules+1] = match .. " " .. proto .. " dport 53 counter drop"
        end
      end
    end
    rules[#rules+1] = "}"
  end
  return table.concat(rules, "\n") .. "\n", chain
end
local function normalize(s)
  -- Anonymous ether_addr sets have no defined listing order.
  local text = (s or ""):gsub("counter packets %d+ bytes %d+", "counter")
  text = text:gsub("ether saddr%s*{([%x:,%s]+)}", function(group)
    local entries = {}
    for v in group:gmatch("[^,%s]+") do entries[#entries+1] = v:lower() end
    table.sort(entries)
    return "ether saddr {" .. table.concat(entries,",") .. "}"
  end)
  return text:gsub("%s+", " "):match("^%s*(.-)%s*$")
end
local function inspect()
  local first = capture("nft -ny list table inet " .. primary)
  local second = capture("nft -ny list chain inet fw4 tk_bound_forward && nft -ny list chain inet fw4 tk_bound_input")
  local fw = second and second:gsub("table inet fw4%s*{",""):gsub("}%s*}","}")
  return first, fw
end
local function update(text)
  local batch = dir .. "/update.batch"
  if not put(batch, text) then return false end
  -- A single nft transaction rolls back on any rejected statement.
  return os.execute("nft -f " .. batch) == 0
end
local function known_ips(lan)
  local owners, ips = {}, {}
  local neighbors = capture("ip neigh show")
  if not neighbors then return end
  for line in neighbors:gmatch("[^\n]+") do
    local ip, dev, m = line:match("^(%S+) dev (%S+).- lladdr (%S+)")
    if dev == lan and mac(m) then owners[ip] = mac(m) end
  end
  local wall = os.time()
  for line in (read("/tmp/dhcp.leases") or ""):gmatch("[^\n]+") do
    local expires, m, ip = line:match("^(%d+)%s+(%S+)%s+(%S+)")
    if ip and not owners[ip] and (expires == "0" or tonumber(expires) > wall) then
      owners[ip] = mac(m)
    end
  end
  for ip,m in pairs(owners) do
    if ip:match("^[%x.:]+$") then
      ips[m] = ips[m] or {}
      ips[m][ip] = true
    end
  end
  return ips
end

-- Each device owns its retry timer. Never take down a healthy proxy just
-- because a different device has no IP address or stale flow information.
local function check_ip(ip, retry)
  local where = (ip:find(":") and " -f ipv6" or " -f ipv4") .. " -s " .. ip
  local flows = capture("conntrack -L" .. where)
  if not flows then return false end
  if not flows:find("%S") or (retry and not flows:find("OFFLOAD",1,true)) then return true end
  os.execute("conntrack -D" .. where .. " >/dev/null 2>&1")
  flows = capture("conntrack -L" .. where)
  return flows and not flows:find("OFFLOAD",1,true)
end
local function drain(queue,lan,now)
  local due = {}
  for m,job in pairs(queue) do
    if job.at <= now then due[#due+1]=m end
  end
  if #due == 0 then return end
  table.sort(due,function(x,y)
    if queue[x].at == queue[y].at then return x < y end
    return queue[x].at < queue[y].at
  end)
  local ips = known_ips(lan)
  local budget = 6
  for _,m in ipairs(due) do
    local job = queue[m]
    if not ips or not ips[m] then
      -- Absence is not proof that the old connection has been removed.
      job.at = now + 5
      if not ips then job.reason = "neighbors" end
    elseif budget > 0 then
      budget = budget - 1
      local failed, ipv4 = false, false
      for ip in pairs(ips[m]) do
        if not ip:find(":") then ipv4 = true end
        if not check_ip(ip,job.tries > 0) then failed = true end
      end
      if failed then
        job.tries = math.min(5,job.tries+1)
        job.at = now + math.min(60,5 * 2^(job.tries-1))
        job.reason = "flows"
      elseif ipv4 then
        queue[m] = nil
      else
        job.at = now + 5
      end
    end
  end
end
local function parse_queue(data)
  if not data then return {} end
  local ok,q = pcall(json.parse,data)
  if not ok or type(q) ~= "table" or not next(q) then return end
  for m,j in pairs(q) do
    if mac(m) ~= m or type(j) ~= "table" or type(j.at) ~= "number" or
      type(j.tries) ~= "number" or type(j.reason) ~= "string" then return end
  end
  return q
end
-- Only an explicit edit of that MAC in the binding form can authorize its
-- disappearance. The nonce is committed alongside the edit, not on reload.
local function release_ticket(edit,now)
  if type(edit)~="string" or #edit~=36 or not edit:match("^[%x%-]+$") then return {} end
  local path = dir .. "/edit-" .. edit
  local ticket = read(path)
  if not ticket then return {} end
  local time,body = ticket:match("^(%d+)\n(.*)$")
  if not time or now-tonumber(time)>1800 then return {} end
  local allowed = {}
  for m in body:gmatch("%S+") do if mac(m) then allowed[mac(m)]=true end end
  return allowed,path
end

local function main()
  local now = uptime()
  local saved,backup,active = read(snapshot),read(reserve),read(runtime)
  local old_lan,prev = unpack_copy(active)
  if not prev then old_lan,prev = unpack_copy(backup) end
  if not prev then old_lan,prev = decode(saved) end
  local trusted,lan,set,edit = pcall(config)
  local problem, retained = nil,{}
  if not trusted then
    problem = "config"
    if not prev then
      if mode~="--check" then put(status,json.stringify({at=now,error="missing"})) end
      return false
    end
    lan,set = old_lan,prev
  end
  local allowed,ticket = release_ticket(edit,now)
  for m in pairs(prev or {}) do
    if not set[m] and not allowed[m] then
      retained[m] = "retained"
      set[m] = true
    end
  end
  local desired = encode(lan,set)
  local sealed = seal(desired)
  local function standalone(device,members)
    return "table inet " .. primary .. " {\n" .. policy(device,members,false) .. "}\n"
  end
  local first = standalone(lan,set)
  local second, chains = policy(lan,set,true)
  local live, fw = inspect()
  local a,b = normalize(live)==normalize(first), normalize(fw)==normalize(second)
  local queued = read(pending)
  if mode=="--check" then
    return trusted and not next(retained) and a and b and not queued and
      saved==desired and active==sealed and backup==sealed and read(fragment)==second
  end
  local cold = mode=="--early" and not active
  local queue = parse_queue(queued)
  local reset = not queue
  queue = queue or {}
  for m in pairs(queue) do if not set[m] then queue[m]=nil end end
  local gap = not a and not b
  if gap and prev and old_lan==lan then
    -- A plain edit changes both expected sets. Distinguish it from losing
    -- both layers while the same edit is in flight.
    gap = normalize(live)~=normalize(standalone(old_lan,prev)) and
          normalize(fw)~=normalize(policy(old_lan,prev,true))
  end
  if not cold then
    for m in pairs(set) do
      if reset or gap or not prev or not prev[m] or old_lan~=lan then
        queue[m] = queue[m] or {at=now,tries=0,reason="waiting"}
      end
    end
  end
  local recorded = not next(queue) or put(pending,json.stringify(queue))
  if not a then
    local delete = live and ("delete table inet " .. primary .. "\n") or ""
    a = update(delete .. first)
  end
  -- Even when the standalone transaction fails, fw4 must still get the
  -- current list. During early boot the include is its only source.
  local published = put(fragment,second)
  if not b and capture("nft list chain inet fw4 forward") then
    local changes = {}
    for _,name in ipairs(chains) do
      local target = "chain inet fw4 " .. name
      changes[#changes+1] = "add " .. target
      changes[#changes+1] = "flush " .. target
      changes[#changes+1] = "delete " .. target
    end
    b=update(table.concat(changes,"\n") .. "\ntable inet fw4 {\n" .. second .. "}\n")
  end
  if not a then
    put(status,json.stringify({at=now,error="primary"}))
    return false
  end
  local mem = put(runtime,sealed)
  local disk = put(snapshot,desired)
  local spare = put(reserve,sealed)
  if ticket and mem and disk and spare then os.remove(ticket) end
  if next(queue) then drain(queue,lan,now) end
  if next(queue) then
    recorded = put(pending,json.stringify(queue))
  elseif recorded then
    os.remove(pending)
  end
  if not b or not published then problem="secondary" end
  if not mem or not disk or not spare or not recorded then problem="storage" end
  local states = {}
  for m in pairs(set) do
    states[m] = retained[m] or (queue[m] and queue[m].reason) or "ok"
  end
  local drops=0
  for n in ((live or "").." "..(fw or "")):gmatch("counter packets (%d+) bytes %d+ drop") do drops=drops+tonumber(n) end
  put(status,json.stringify({at=now,error=problem,devices=states,drops=drops}))
  -- Per-device pending work is not a global apply failure. --check, unlike
  -- apply, still requires every connection to be verified.
  if mode=="--early" then return trusted and published and mem and disk and spare end
  return trusted and b and published and recorded and mem and disk and spare
end
os.exit(main() and 0 or 1)
