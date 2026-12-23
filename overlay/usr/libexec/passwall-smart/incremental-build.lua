local uci=require "luci.model.uci".cursor()
local json=require "luci.jsonc"
local b={}; uci:foreach("passwall_smart","binding",function(s) if not b.mac then b=s end end)
assert(b.mac and b.node,"no smart binding")
local n=uci:get_all("passwall",b.node); assert(n and n.type=="Xray" and n.protocol=="socks","only Xray Socks supported")
local p=io.popen("find /tmp/etc/passwall/acl -type f -name '*_11201.json' | head -1")
local base=p:read("*l"); p:close(); assert(base and #base>0,"no active ACL config")
local f=assert(io.open(base)); local cfg=assert(json.parse(f:read("*a"))); f:close()
for _,v in ipairs(cfg.inbounds or {}) do if v.port==11201 then v.port=12052 end end
local oldtag=nil
for _,v in ipairs(cfg.outbounds or {}) do if v.protocol=="socks" and v.settings then oldtag=v.tag; local s=v.settings; s.address=n.address; s.port=tonumber(n.port); s.user=n.username or ""; s.pass=n.password or ""; v.tag=b.node..":"..(n.remarks or b.node) end end
assert(oldtag,"no socks outbound")
local newtag=b.node..":"..(n.remarks or b.node)
local function walk(x) if type(x)=="table" then for k,v in pairs(x) do if type(v)=="string" then x[k]=v:gsub(oldtag,newtag) else walk(v) end end end end
walk(cfg)
local out="/etc/passwall-smart/incremental/next.json"; local o=assert(io.open(out,"w")); o:write(json.stringify(cfg,1)); o:close(); print(out)
