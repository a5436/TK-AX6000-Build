local api = require "luci.passwall.api"
-- No page title and no description: the tab strip above already says which page
-- this is, and the paragraph only pushed the table further down the screen.
local m = Map("passwall_smart")
local sys = require "luci.sys"
local jsonc = require "luci.jsonc"
local hints = {}
local function add_hint(mac, label, replace)
  mac = (mac or ""):upper()
  if mac:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") then
    if replace or not hints[mac] then hints[mac] = label or "在线设备" end
  end
end
-- Use boot-local observations only. The system-wide hints also include
-- persistent reservations, which would bring old candidates back after reboot.
local function read_runtime_lines(path, visit)
  local file = io.open(path, "r")
  if not file then return end
  for line in file:lines() do visit(line) end
  file:close()
end
read_runtime_lines("/tmp/dhcp.leases", function(line)
  local _, mac, ip, host = line:match("^(%S+)%s+(%S+)%s+(%S+)%s+(%S+)")
  if mac then add_hint(mac, (host and host ~= "*" and host .. " · " or "") .. "IP " .. (ip or ""), true) end
end)
read_runtime_lines("/proc/net/arp", function(line)
  local ip, mac, dev = line:match("^(%S+)%s+%S+%s+%S+%s+(%S+)%s+%S+%s+(%S+)")
  if mac and dev == "br-lan" then add_hint(mac, "在线 · IP " .. ip) end
end)
for iface in sys.exec("ubus list 'hostapd.*' 2>/dev/null"):gmatch("[^\r\n]+") do
  if iface:match("^hostapd%.[%w_.-]+$") then
    local info = jsonc.parse(sys.exec("ubus call " .. iface .. " get_clients 2>/dev/null")) or {}
    for mac in pairs(info.clients or {}) do add_hint(mac, "Wi-Fi 在线设备") end
  end
end
m.uci:foreach("passwall_smart", "binding", function(binding)
  local label = binding.name and binding.name ~= "" and ("已绑定 · " .. binding.name) or "已绑定设备"
  add_hint(binding.mac, label)
  add_hint(binding.mac2, label)
end)
local nodes, node_ids = {}, {}
local function simple_shunt(node)
  return node[".name"] == "simpleshunt" and node.protocol == "_shunt"
end

-- The remarks repeat (the same provider numbering appears on every server
-- group), so a bare remark cannot tell two nodes apart in a dropdown - picking
-- the wrong one of five identical entries sets the wrong exit. Every label
-- carries the server address beside the remark, and ties are broken by section
-- name so the list always comes up in the same order.
local function node_label(s)
  local remarks = s.remarks
  if not remarks or remarks == "" then remarks = nil end
  local where = nil
  if s.address and s.address ~= "" then
    where = tostring(s.address)
    if s.port and tostring(s.port) ~= "" then where = where .. ":" .. tostring(s.port) end
  end
  if remarks and where then return remarks .. " · " .. where end
  return remarks or where or s[".name"]
end

m.uci:foreach("passwall", "nodes", function(s)
  if simple_shunt(s) then return end
  node_ids[s[".name"]] = true
  nodes[#nodes + 1] = { id = s[".name"], label = node_label(s) }
end)
-- Keep stale values representable. LuCI otherwise renders the deleted node ID
-- as the literal word "missing" and refuses to save the row.
m.uci:foreach("passwall_smart", "binding", function(b)
  if b.node and b.node ~= "" and not node_ids[b.node] then
    node_ids[b.node] = true
    nodes[#nodes + 1] = { id = b.node, label = "节点已删除（该设备断网）" }
  end
end)
table.sort(nodes, function(a, b)
  if a.label ~= b.label then return a.label < b.label end
  return a.id < b.id
end)

local relay = m:section(NamedSection, "relay", "relay", translate("统一前置中转"))
relay.addremove = false
local relay_enabled = relay:option(Flag, "enabled", translate("S5 保护模式"))
relay_enabled.default = "0"
local relay_node = relay:option(ListValue, "preproxy_node", translate("统一前置节点"))
relay_node.rmempty = true
relay_node:value("", translate("-- 未选择 --"))
m.uci:foreach("passwall", "nodes", function(n)
  if simple_shunt(n) then return end
  -- The relay has to be a node we can dial directly, so the SOCKS/HTTP
  -- upstreams imported for the devices are not offered here.
  if n.passwall_smart ~= "1" and n.type and n.type ~= "Socks"
     and n.protocol ~= "socks" and n.protocol ~= "http" then
    relay_node:value(n[".name"], node_label(n))
  end
end)
local automatic=relay:option(Flag,"auto_switch",translate("自动切换"))
automatic.default="0"
automatic.rmempty=true
local original=m.uci:get("passwall_smart","relay","preproxy_node") or ""
local enabled=m.uci:get("passwall_smart","relay","auto_switch")=="1"
local field=relay:option(DummyValue,"_auto_info","")
field.rawhtml=true
function field.cfgvalue()
  local text=""
  if enabled then
    local fs=require "nixio.fs"
    local state=(fs.readfile("/var/run/tk-relay/status") or ""):match("^(%w+)")
    local last,stamp=(fs.readfile("/var/run/tk-relay/last") or ""):match("^([%w_]+) (%d%d:%d%d)")
    local labels={watching="监测中",waiting="故障确认中",checking="正在验证链路",cooling="切换冷却中",
        none="暂无通过验证的备用中转",unknown="检测待确认",applying="切换应用中",deferred="等待应用",off="待启动"}
    text=labels[state] or "待检测"
    if last==original and stamp then text=text.." · 自动切换 "..stamp end
  end
  local id=original:match("^[%w_]+$") or ""
  return '<input type="hidden" name="tk_relay_original" value="'..id..'"><span style="color:#67dce3">'..text..'</span>'
end
local write_relay=relay_node.write
function relay_node.write(self,section,value)
  local before=m:formvalue("tk_relay_original")
  if before and value==before and before~=original then return end
  return write_relay(self,section,value)
end
local apply_queued = false
local function queue_apply()
  if apply_queued then return end
  apply_queued = true
  api.sys.call("( /usr/libexec/passwall-smart/queue-apply ) >/tmp/passwall-smart-incremental-ui.log 2>&1 &")
end

-- The Guard page is no longer in the menu, so this is the only place that tells
-- the operator a bound device is offline on purpose (no usable node) rather
-- than because the proxy is broken.
--
-- SimpleSection, not NamedSection: the card is computed from live state, and a
-- NamedSection only renders when a uci section of that name exists - with none,
-- the card silently did not appear at all, so the operator never saw the
-- blocked-device warning this card exists for. A SimpleSection renders from its
-- own content and needs nothing from uci.
local status = m:section(SimpleSection)
local status_view = status:option(DummyValue, "_state", "")
status_view.rawhtml = true
status_view.cfgvalue = function()
  local function build()
    local total, blocked, nomac = 0, {}, 0
    local function full_mac(x)
      return type(x) == "string" and x:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") ~= nil
    end
    m.uci:foreach("passwall_smart", "binding", function(b)
      total = total + 1
      -- A row without any full MAC manages nothing (the engine skips it), so it
      -- is neither "blocked" nor deployed: it gets its own note, because a row
      -- that silently does nothing is exactly the confusion worth naming.
      if not (full_mac(b.mac) or full_mac(b.mac2)) then
        nomac = nomac + 1
        return
      end
      local usable = false
      if b.node and b.node ~= "" then
        local node = m.uci:get_all("passwall", b.node)
        usable = node ~= nil and (node.type == "Xray" or node.type == "Socks")
      end
      if not usable then
        local label = (b.name and b.name ~= "" and b.name) or b.mac or b[".name"] or "?"
        blocked[#blocked + 1] = require("luci.xml").pcdata(label)
      end
    end)
    local out = {}
    out[#out + 1] = string.format("共 %d 条绑定。", total)
    out[#out + 1] = '<span id="tk-guard-summary" role="status">正在校验防直连…</span>'
    if nomac > 0 then
      out[#out + 1] = string.format("<br /><span style=\"color:#b47a33\">有 %d 行还没填完整的 MAC，暂不生效。</span>", nomac)
    end
    if #blocked > 0 then
      out[#out + 1] = "<br /><span style=\"color:#b43333\">未选择有效节点，被断网保护："
        .. table.concat(blocked, "、") .. "</span>"
    end
    return "<span id=\"tk-binding-summary\" class=\"tk-binding-summary\">" .. table.concat(out) .. "</span>"
  end
  local ok, html = pcall(build)
  return ok and html or ""
end

-- A dropdown in the first row opens upwards and used to be clipped by the
-- table's scroll container; this section only carries the CSS that fixes it.
local dropdowns = m:section(SimpleSection)
dropdowns.template = "passwall_smart/dropdown_fix"

-- The searchable dropdown for the MAC fields: a panel with the search entry at
-- the top (which doubles as the custom-value input, so an address that is not
-- in the pool is still one Enter away) and the filtered candidates below. The
-- panel reads the shared datalist below, which also stays as the no-script
-- fallback: if the script cannot run, the browser's own filtering takes over.
local macfilter = m:section(SimpleSection)
macfilter.template = "passwall_smart/mac_filter"

-- The candidate MAC pool for both MAC fields, rendered once as a native
-- <datalist>: the browser then filters it while the operator types, so two hex
-- characters (front, back, or anywhere) narrow dozens of devices down to the
-- one being looked for. The old widget put every device in one unfiltered
-- dropdown, which was unreadable at 40+ devices, and the stack does not run
-- template scripts, so the filter has to be plain HTML. The labels come from
-- DHCP leases, ARP and hostapd and can contain anything, so they are escaped.
-- The binding fields share the same rpcd session as the original CBI form.
-- Keep session credentials on stdin and let CBI apply the staged changes.
local binding_fields = {name=true, mac=true, mac2=true, node=true}
local function stage_binding(self, section, option, value)
  local session = self.uci:get_session_id()
  if type(session) ~= "string" then error("Binding request has no UCI session") end
  local payload = assert(jsonc.stringify({session=session, section=section, option=option, value=value}))
  local nixio = require "nixio"
  local input, writer = nixio.pipe()
  if not input or not writer then error("Cannot open binding save pipe") end
  local pid = nixio.fork()
  if pid == 0 then
    writer:close()
    nixio.dup(input, nixio.stdin)
    input:close()
    nixio.exec("/usr/libexec/passwall-smart/tk-deployment-budget", "stage-binding")
    os.exit(127)
  end
  input:close()
  if not pid then writer:close(); error("Cannot start binding save") end
  local written = 0
  while written < #payload do
    local count = writer:write(payload:sub(written + 1))
    if not count or count <= 0 then break end
    written = written + count
  end
  writer:close()
  local _, kind, code = nixio.waitpid(pid)
  if written ~= #payload or kind ~= "exited" or code ~= 0 then
    error("Cannot save binding field")
  end
  return true
end

function m.set(self, section, option, value)
  if type(value) == "string" and binding_fields[option]
     and self.uci:get(self.config, section) == "binding" then
    return stage_binding(self, section, option, value)
  end
  return Map.set(self, section, option, value)
end

function m.del(self, section, option)
  if binding_fields[option] and self.uci:get(self.config, section) == "binding" then
    return stage_binding(self, section, option, nil)
  end
  return Map.del(self, section, option)
end

local hint_list = {}
for address, label in pairs(hints) do hint_list[#hint_list + 1] = { mac = address, label = label } end
table.sort(hint_list, function(a, b) return a.mac < b.mac end)
local macpool = m:section(SimpleSection)
local macpool_html = macpool:option(DummyValue, "_mac_pool", "")
macpool_html.rawhtml = true
macpool_html.cfgvalue = function()
  local xml = require("luci.xml")
  local out = { '<datalist id="tk-mac-hints">' }
  for _, item in ipairs(hint_list) do
    out[#out + 1] = string.format('<option value="%s">%s</option>', item.mac, xml.pcdata(item.label or ""))
  end
  out[#out + 1] = "</datalist>"
  return table.concat(out)
end

local s = m:section(TypedSection, "binding", translate("设备列表"))
s.anonymous, s.addremove, s.sortable, s.template = true, true, true, "cbi/tblsection"
local name = s:option(Value, "name", translate("名称"))
name.rmempty, name.placeholder = true, translate("例如：手机1（可选）")
-- A MAC may be left empty: a half-filled row is a normal way to prepare a
-- binding before the phone shows up, and the engine skips rows without a full
-- MAC anyway - but the CBI default of "required" made saving such a row fail
-- with a bare English "missing", which reads as a malfunction. The datatype
-- check is dropped for the same reason (its failure prints a bare "invalid");
-- the shell adds a friendly Chinese guard on submit instead, and the engine's
-- own MAC check is the real gate.
local mac = s:option(Value, "mac", translate("MAC地址"))
mac.rmempty, mac.datatype = true, false
mac.placeholder = translate("点开可选设备；留空则本行暂不生效")
mac.template = "passwall_smart/mac_input"
-- A row may name one or two devices. They share its node but are otherwise
-- independent, so filling either field alone is a complete binding.
local mac2 = s:option(Value, "mac2", translate("MAC地址 2"))
mac2.rmempty, mac2.datatype = true, false
mac2.template = "passwall_smart/mac_input"
mac2.placeholder = translate("可留空")
local node = s:option(ListValue, "node", translate("节点"))
node.rmempty = true
node:value("", translate("-- 未选择（该设备断网） --"))
for _, item in ipairs(nodes) do node:value(item.id, item.label) end
local function validate_selection(self,value,section)
  if not value or value=="" or m.uci:get("passwall_smart",section,self.option)==value then return value end
  local code = sys.exec("/usr/libexec/passwall-smart/tk-deployment-budget validate-node " ..
    require("luci.util").shellquote(value) .. " 2>/dev/null"):match("^([a-z]+)%s*$")
  if code ~= "ok" then
    local errors = {
      missing = "节点不存在，请重新选择",
      protocol = "节点缺少协议",
      address = "节点地址无效",
      port = "节点端口应为 1–65535",
      user = "节点缺少用户 ID",
      password = "节点缺少密码"
    }
    return nil, errors[code] or "暂时无法校验节点，请重试"
  end
  return value
end
node.validate=validate_selection
relay_node.validate=validate_selection
local row_save = s:option(Button, "_save_row", translate("操作"))
row_save.inputtitle, row_save.inputstyle = translate("保存并应用"), "apply"
function row_save.write() end
-- A row button posts the CBI form. Restrict parsing to its row so that
-- edits elsewhere in the form, including the relay, are not saved with it.
local selected_row
local removed = {}
local function remember(old)
  if type(old)=="string" and old:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") then
    removed[old:lower()] = true
  end
end
-- Remember actual removals. A missing form field, sorting rows, or
-- modifying only a relay must never be treated as a request to unbind.
function s.remove(self,section)
  local a,b = m.uci:get("passwall_smart",section,"mac"),m.uci:get("passwall_smart",section,"mac2")
  local result = TypedSection.remove(self,section)
  if result or not m.uci:get("passwall_smart",section) then remember(a);remember(b) end
  return result
end
local batch_remove = {}
local vue_action
local function require_clean_session(self)
  local pending = self.uci:changes()
  if type(pending) ~= "table" or next(pending) then
    error("Another configuration edit is pending")
  end
end
local function read_vue_binding(self)
  local values = {}
  for _,key in ipairs({"name", "mac", "mac2", "node"}) do
    local value = self:formvalue("tk_binding_" .. key)
    if type(value) ~= "string" or #value > 1024 or value:find("%c") then
      error("Invalid binding input")
    end
    if (key == "mac" or key == "mac2") and value ~= ""
       and not value:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") then
      error("Invalid MAC address")
    end
    values[key] = value
  end
  if values.node ~= "" and not validate_selection(node, values.node, "") then
    error("Invalid node selection")
  end
  return values
end

local function apply_vue_action(self, op)
  require_clean_session(self)
  if op == "relay" then
    local ok, before = pcall(jsonc.parse, self:formvalue("tk_relay_snapshot") or "")
    local current = self.uci:get_all("passwall_smart","relay")
    if not ok or type(before) ~= "table" or type(current) ~= "table"
       or before.node ~= (current.preproxy_node or "")
       or before.enabled ~= (current.enabled == "1")
       or before.autoSwitch ~= (current.auto_switch == "1") then
      error("Relay configuration changed, reload first")
    end
    local selected = self:formvalue("tk_relay_node")
    local mode = self:formvalue("tk_relay_enabled")
    local auto = self:formvalue("tk_relay_auto")
    if type(selected) ~= "string" or #selected > 128
       or (mode ~= "0" and mode ~= "1") or (auto ~= "0" and auto ~= "1") then
      error("Invalid relay request")
    end
    if selected ~= before.node and selected ~= "" then
      local candidate = self.uci:get_all("passwall",selected)
      local protocol = candidate and candidate.protocol
      if not candidate or candidate[".type"] ~= "nodes" or candidate.passwall_smart=="1"
         or not candidate.type or candidate.type=="Socks" or type(protocol)~="string"
         or protocol=="socks" or protocol=="http" or protocol:sub(1,1)=="_"
         or not validate_selection(relay_node,selected,"relay") then error("Invalid relay node") end
    end
    if auto=="1" and (mode~="1" or selected=="") then error("Automatic switch requires a primary relay") end
    local saved = self.uci:set("passwall_smart","relay","enabled",mode)
      and self.uci:set("passwall_smart","relay","auto_switch",auto)
      and self.uci:set("passwall_smart","relay","preproxy_node",selected)
    if not saved then self.uci:revert("passwall_smart"); error("Cannot save relay settings") end
  elseif op == "order" then
    local ok, submitted = pcall(jsonc.parse,self:formvalue("tk_binding_order") or "")
    local current, original_order = {}, {}
    if not ok or type(submitted)~="table" or type(submitted.before)~="table" then error("Invalid binding order") end
    local read = self.uci:foreach("passwall_smart",nil,function(row)
      current[#current+1] = row[".name"]
      if row[".type"]=="binding" then original_order[#original_order+1]=row[".name"] end
    end)
    if not read or #original_order ~= #submitted.before then error("Binding list changed, reload first") end
    local offset
    for i,id in ipairs(original_order) do
      if submitted.before[i] ~= id then error("Binding order changed, reload first") end
      if submitted.id==id then offset=i end
    end
    if submitted.direction~=-1 and submitted.direction~=1 then error("Invalid move direction") end
    local other=offset and offset+submitted.direction
    if not other or not original_order[other] then error("Invalid move target") end
    local first,second=original_order[offset],original_order[other]
    for index,id in ipairs(current) do
      if id==first then current[index]=second elseif id==second then current[index]=first end
    end
    if not self.uci:reorder("passwall_smart", current) then
      self.uci:revert("passwall_smart"); error("Cannot save binding order")
    end
  elseif op == "create" then
    local values = read_vue_binding(self)
    local ok, result = pcall(function()
      local id = assert(self.uci:add("passwall_smart", "binding"))
      for field,value in pairs(values) do
        if value ~= "" then assert(stage_binding(self, id, field, value)) end
      end
    end)
    if not ok then self.uci:revert("passwall_smart"); error(result) end
  elseif op == "delete" then
    local snapshot = self:formvalue("tk_row_snapshot") or ""
    local ok, previous = pcall(jsonc.parse, snapshot)
    if not ok or type(previous) ~= "table" or type(previous.id) ~= "string"
       or not previous.id:match("^[%w_%-]+$") or self.uci:get("passwall_smart",previous.id) ~= "binding" then
      error("Invalid binding snapshot")
    end
    for _,key in ipairs({"name","mac","mac2","node"}) do
      if previous[key] ~= (self.uci:get("passwall_smart",previous.id,key) or "") then
        error("Binding changed, reload first")
      end
    end
    assert(self.uci:delete("passwall_smart",previous.id), "Cannot remove binding")
    remember(previous.mac)
    remember(previous.mac2)
  else
    error("Invalid binding action")
  end
  self.changed = true
  self.flow.autoapply = true
end
function m.on_parse(self)
  vue_action = self:formvalue("tk_binding_action")
  if vue_action then
    apply_vue_action(self, vue_action)
    return
  end
  for _, section in ipairs(s:cfgsections()) do
    if self:formvalue(row_save:cbid(section)) then
      selected_row = section
      self.flow.autoapply = true
      break
    end
  end
  local snapshot = self:formvalue("tk_row_snapshot")
  if snapshot then
    require_clean_session(self)
    local ok, previous = pcall(jsonc.parse, snapshot)
    if not ok or type(previous) ~= "table" or not selected_row or previous.id ~= selected_row then
      error("Invalid binding snapshot")
    end
    for _, key in ipairs({"name", "mac", "mac2", "node"}) do
      local current = self.uci:get("passwall_smart", selected_row, key) or ""
      if previous[key] ~= current then error("Binding changed, reload first") end
      local new = self:formvalue("cbid.passwall_smart." .. selected_row .. "." .. key)
      if type(new) ~= "string" then error("Binding field missing") end
      if key == "node" and new ~= current and new ~= "" then
        local accepted, reason = validate_selection(node, new, selected_row)
        if not accepted then error(reason or "Invalid node selection") end
      end
      if (key == "mac" or key == "mac2") and new ~= ""
         and not new:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") then error("Invalid MAC address") end
    end
  end
  if not selected_row then
    for _,section in ipairs(s:cfgsections()) do
      local entry = self:formvalue("tk_delete_"..section)
      if entry then
        local a=self.uci:get("passwall_smart",section,"mac") or ""
        local b=self.uci:get("passwall_smart",section,"mac2") or ""
        if entry=="|" or entry~=a.."|"..b then error("Binding changed, reload first") end
        batch_remove[#batch_remove+1]=section
      end
    end
  end
  for _,section in ipairs(s:cfgsections()) do
    if not selected_row or section == selected_row then
      for _,field in ipairs({mac,mac2}) do
        local old = self.uci:get("passwall_smart",section,field.option)
        local new = self:formvalue(field:cbid(section))
        if old and type(new)=="string" and new:lower()~=old:lower() and
           (new=="" or new:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$")) then
          remember(old)
        end
      end
    end
  end
end
function m.on_before_save(self)
  for _,section in ipairs(batch_remove) do s:remove(section) end
  if not next(removed) then return end
  local fs = require "nixio.fs"
  local id = (fs.readfile("/proc/sys/kernel/random/uuid") or ""):match("^[%x%-]+")
  local stamp = (fs.readfile("/proc/uptime") or ""):match("^%d+")
  if not id or not stamp then
    if vue_action then self.uci:revert("passwall_smart"); error("Cannot prepare binding release") end
    return
  end
  local dir = "/var/run/tk-guard/edit-"
  local previous = self.uci:get("passwall_smart","relay","tk_guard_edit")
  if type(previous)=="string" and previous:match("^[%x%-]+$") then
    local t,body = (fs.readfile(dir..previous) or ""):match("^(%d+)\n(.*)$")
    if t and tonumber(stamp)-tonumber(t)<1800 then
      for addr in body:gmatch("%S+") do remember(addr) end
    end
  end
  local lines = {stamp}
  for addr in pairs(removed) do lines[#lines+1] = addr end
  local ticket = dir..id
  local recorded = fs.writefile(ticket,table.concat(lines,"\n").."\n")
    and self.uci:set("passwall_smart","relay","tk_guard_edit",id)
  if vue_action and not recorded then
    fs.unlink(ticket)
    self.uci:revert("passwall_smart")
    error("Cannot prepare binding release")
  end
end
function relay.parse(self, ...)
  if vue_action then return end
  if not selected_row then return NamedSection.parse(self, ...) end
end
function s.parse(self, ...)
  if vue_action then return end
  if not selected_row then return TypedSection.parse(self, ...) end
  local cfgsections, addremove, sortable = self.cfgsections, self.addremove, self.sortable
  self.cfgsections = function() return { selected_row } end
  self.addremove, self.sortable = false, false
  TypedSection.parse(self, ...)
  self.cfgsections, self.addremove, self.sortable = cfgsections, addremove, sortable
end
function m.on_after_commit(self)
  local api = require "luci.passwall.api"
  api.sys.call("/usr/libexec/passwall-smart/wifi-killswitch >/tmp/passwall-smart-wifi-killswitch.log 2>&1")
end
function m.on_before_apply(self) queue_apply() end
return m
