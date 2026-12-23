local f = SimpleForm("passwall_smart_guard", translate("Guard"),
  translate("保存应用期间防止已绑定设备回流直连；异常时保持封锁。"))
local state = f:field(DummyValue, "state", translate("当前检查"))
state.rawhtml = true
state.cfgvalue = function()
  return luci.sys.exec("/usr/libexec/passwall-smart/guard-check 2>/dev/null")
end
local log = f:field(DummyValue, "log", translate("最近记录"))
log.rawhtml = true
log.cfgvalue = function()
  local t = luci.sys.exec("tail -8 /tmp/passwall-smart-guard.log 2>/dev/null")
  return "<pre>" .. (t:gsub("<", "&lt;"):gsub(">", "&gt;")) .. "</pre>"
end
return f
