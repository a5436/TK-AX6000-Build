-- Build an isolated, loopback-only test. No edits to the live routing table.
local u=require("luci.model.uci").cursor()
local j=require "luci.jsonc"
local x=require "luci.passwall.util_xray"
local dir="/var/run/tk-relay/"
local old=u:get("passwall_smart","relay","preproxy_node")
local function get(id) return id and u:get_all("passwall",id) end
local function safe(id) return id and id:match("^[%w_]+$") end
local function endpoint(n)
 if not n or not safe(n[".name"]) or n.type~="Xray" or n.passwall_smart=="1" or
    not n.protocol or n.protocol=="socks" or n.protocol=="http" or n.protocol:sub(1,1)=="_" then return end
 local a,p=n.address,tonumber(n.port)
 if a and #a<254 and a:match("^[%w][%w%.%-]*$") and p and p>0 and p<65536 and p%1==0 then
  return n[".name"].." "..a.." "..p
 end
end
assert(u:get("passwall_smart","relay","auto_switch")=="1" and u:get("passwall_smart","relay","enabled")=="1")
local id=arg[1] or old
local relay=get(id)
assert(endpoint(relay) and endpoint(get(old)))
local lands,seen={},{}
u:foreach("passwall_smart","binding",function(b)
 if not ((b.mac or ""):find(":") or (b.mac2 or ""):find(":")) then return end
 if not safe(b.node) then return end
 local n=get(b.node)
 if n and (n.type=="Socks" or n.protocol=="socks") and not seen[b.node] then
  seen[b.node]=true;lands[#lands+1]=n
 end
end)
assert(#lands>0)
if not arg[1] then
 print(endpoint(relay))
 u:foreach("passwall","nodes",function(n)
  if n[".name"]~=old and endpoint(n) then print(endpoint(n)) end
 end)
 return
end
local function outbound(n,tag)
 local out=assert(x.gen_outbound("tk-auto-"..tag,n,tag))
 out.tag=tag;out._id=nil;out._flag=nil;out._flag_proxy_tag=nil
 return out
end
local pre=outbound(relay,"relay")
local cfg={log={loglevel="none",access="none",error="none"},inbounds={},
 outbounds={{tag="deny",protocol="blackhole"},pre},routing={rules={}}}
local function inbound(tag,port)
 local name="in-"..tag
 table.insert(cfg.inbounds,{tag=name,listen="127.0.0.1",port=port,protocol="socks",settings={auth="noauth",udp=false}})
 table.insert(cfg.routing.rules,{type="field",inboundTag={name},outboundTag=tag})
end
inbound("relay",26000)
for i,n in ipairs(lands) do
 local tag="s"..i
 local out=outbound(n,tag)
 out.streamSettings=out.streamSettings or {}
 local opt=out.streamSettings.sockopt or {}
 opt.dialerProxy="relay";out.streamSettings.sockopt=opt
 table.insert(cfg.outbounds,out)
 inbound(tag,26000+i)
end
local f=assert(io.open(dir.."probe.json","w"))
assert(f:write(j.stringify(cfg)));assert(f:close())
print(#lands)
