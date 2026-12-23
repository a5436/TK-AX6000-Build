local m = Map("passwall_smart", translate("S5 统一前置中转"),
  translate("只作用于由手机节点绑定导入的 SOCKS 节点。开启后，所有这些 SOCKS 节点均通过同一个前置节点连接。"))
local s = m:section(NamedSection, "relay", "relay", translate("中转设置"))
local enabled = s:option(Flag, "enabled", translate("S5保护模式"))
enabled.default = "0"
local node = s:option(ListValue, "preproxy_node", translate("统一前置节点"))
node.rmempty = false
node:value("", translate("-- 请选择 --"))
m.uci:foreach("passwall", "nodes", function(n)
  if n.passwall_smart ~= "1" and n.type and n.type ~= "Socks"
     and n.protocol ~= "socks" and n.protocol ~= "http" then
    node:value(n[".name"], n.remarks or n[".name"])
  end
end)
local info = s:option(DummyValue, "info", "")
info.rawhtml = true
info.cfgvalue = function()
  return "<div class='cbi-value-description'>开启后：设备 → 前置节点 → SOCKS 节点 → 目标。关闭后只移除这些 SOCKS 节点的前置设置。</div>"
end
local function sync(self)
  local c = self.uci
  local on = c:get("passwall_smart", "relay", "enabled") == "1"
  local pre = c:get("passwall_smart", "relay", "preproxy_node")
  c:foreach("passwall", "nodes", function(n)
    if n.passwall_smart == "1" and (n.type == "Socks" or n.protocol == "socks" or n.protocol == "http") then
      if on and pre and pre ~= "" then
        c:set("passwall", n[".name"], "chain_proxy", "1")
        c:set("passwall", n[".name"], "preproxy_node", pre)
      else
        c:delete("passwall", n[".name"], "chain_proxy")
        c:delete("passwall", n[".name"], "preproxy_node")
      end
    end
  end)
  c:commit("passwall")
end
function m.on_before_commit(self) sync(self) end
function m.on_before_apply(self)
  require("luci.passwall.api").sys.call("/usr/libexec/passwall-smart/guard restart >/tmp/passwall-smart-guard.log 2>&1")
end
return m
