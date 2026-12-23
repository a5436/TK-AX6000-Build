local http = require "luci.http"
local util = require "luci.util"

local f = SimpleForm("passwall_smart_socks_import", translate("SOCKS 批量导入"),
  translate("每行一个链接。支持常规 socks://用户名:密码@IP:端口#备注，以及旧格式 socks://BASE64(用户名:密码)@IP:端口#备注；同样支持 socks5://。"))

local links = f:field(TextValue, "links", translate("SOCKS 链接"))
links.rows = 12
links.wrap = "off"
links.placeholder = "socks://dXNlcjpwYXNz@1.1.1.1:2333#美1\nsocks5://user:pass@2.2.2.2:2333#美2"

local result = f:field(DummyValue, "result", translate("结果"))
result.rawhtml = true
result.cfgvalue = function()
  return luci.sys.exec("cat /tmp/passwall-smart-socks-import.result 2>/dev/null") or ""
end

local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
local function decode(s) return http.urldecode(s or "") end
local b64alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local function b64decode(input)
  local clean = (input or ""):gsub("%s+", ""):gsub("-", "+"):gsub("_", "/")
  if clean == "" or (#clean % 4) ~= 0 or not clean:match("^[A-Za-z0-9+/]*={0,2}$") then return nil end
  local body = clean:gsub("=", "")
  local out, value, bits = {}, 0, 0
  for i = 1, #body do
    local pos = b64alphabet:find(body:sub(i, i), 1, true)
    if not pos then return nil end
    value = value * 64 + pos - 1
    bits = bits + 6
    while bits >= 8 do
      bits = bits - 8
      out[#out + 1] = string.char(math.floor(value / (2 ^ bits)) % 256)
      value = value % (2 ^ bits)
    end
  end
  return table.concat(out)
end

local function parse(line)
  line = trim(line)
  if line == "" then return nil end
  local _, body = line:match("^(socks5?)://(.*)$")
  if not body then return nil, "不是 socks:// 或 socks5:// 链接" end
  local auth, remark = body:match("^(.-)#(.*)$")
  auth, remark = auth or body, decode(remark)
  local userpass, hostport = auth:match("^(.-)@(.+)$")
  hostport = hostport or auth
  local user, pass = "", ""
  if userpass then
    local normal_user, normal_pass = userpass:match("^([^:]*):(.*)$")
    if normal_user then
      user, pass = decode(normal_user), decode(normal_pass)
    else
      local credentials = b64decode(userpass)
      if not credentials then return nil, "Base64 用户名密码解析失败" end
      user, pass = credentials:match("^([^:]*):(.*)$")
      if not user then return nil, "Base64 内容不是 用户名:密码" end
    end
  end
  local host, port = hostport:match("^%[([^%]]+)%]:(%d+)$")
  if not host then host, port = hostport:match("^([^:]+):(%d+)$") end
  if not host or not port or tonumber(port) < 1 or tonumber(port) > 65535 then return nil, "地址或端口无效" end
  return { address = decode(host), port = port, username = user, password = pass, remarks = remark }
end

local function import_links()
  local raw = links:formvalue("1") or ""
  local c, ok, bad, n = require("luci.model.uci").cursor(), {}, {}, 0
  for line in raw:gmatch("[^\r\n]+") do
    n = n + 1
    local item, err = parse(line)
    if item then
      if item.remarks == "" then item.remarks = string.format("SOCKS-%03d", n) end
      local id = c:add("passwall", "nodes")
      c:set("passwall", id, "passwall_smart", "1")
      c:set("passwall", id, "type", "Socks")
      c:set("passwall", id, "address", item.address)
      c:set("passwall", id, "port", item.port)
      c:set("passwall", id, "username", item.username)
      c:set("passwall", id, "password", item.password)
      c:set("passwall", id, "remarks", item.remarks)
      ok[#ok + 1] = require("luci.xml").pcdata(item.remarks)
    elseif trim(line) ~= "" then
      bad[#bad + 1] = string.format("第%d行：%s", n, require("luci.xml").pcdata(err))
    end
  end
  if #ok > 0 then c:commit("passwall") end
  local out = (#ok > 0 and ("<strong>已导入：</strong>" .. table.concat(ok, "、")) or "") ..
              (#bad > 0 and ("<br /><strong>未导入：</strong>" .. table.concat(bad, "<br />")) or "")
  local rf = io.open("/tmp/passwall-smart-socks-import.result", "w")
  if rf then rf:write(out); rf:close() end
end

f.submit = translate("导入 SOCKS 节点")
f.reset = false
f.handle = function(self, state)
  if state == FORM_VALID then import_links() end
  return true, state
end

return f
