local json=require "luci.jsonc"
local nx=require "nixio"
local dir="/var/run/passwall-smart-incremental/"
local path="/var/run/tk-events/history"
local function read(p)
 local f=io.open(p)
 if not f then return "" end
 local s=f:read("*l");f:close();return s or ""
end
local function decode(s)
 local ok,t=pcall(json.parse,s)
 return ok and type(t)=="table" and t or {}
end
local history=decode(read(path))
local prev,dirty={},false
local function emit(level,text,slot,node)
 local t=os.time()
 local top=history[1]
 if level=="bad" then
  for j,item in ipairs(history) do
   if item.at and t-item.at>=60 then break end
   if item.slot==slot and item.node==node and item.level=="ok" and slot then break end
   if item.level==level and item.slot==slot and item.node==node and item.text==text and item.rev==read(dir.."config.hash"):sub(1,16) then
    top=table.remove(history,j);table.insert(history,1,top);break
   end
  end
 end
 if top and top.text==text and top.slot==slot and top.node==node and top.level==level and top.at and t-top.at<60 then
  top.count=(top.count or 1)+1;top.at=t;top.time=os.date("%H:%M:%S")
 else
  table.insert(history,1,{level=level,text=text,time=os.date("%H:%M:%S"),at=t,slot=slot,node=node,rev=read(dir.."config.hash"):sub(1,16)})
 end
 while #history>100 do table.remove(history) end
 dirty=true
end
local function observe(k,v,label,good,bad)
 if prev[k]~=v and (prev[k]~=nil or not v) then
  local slot,node=k:match("^slot:(%d+):(.+)$")
  emit(v and "ok" or "bad",label..(v and good or bad),tonumber(slot),node)
 end
 prev[k]=v
end
local hash,last,labels
local seen=decode(read("/var/run/tk-events/seen"))
local seenAt=0
local function sampleSeen()
 local now=os.time()
 if now>=seenAt and now-seenAt<30 then return end
 seenAt=now
 local known={}
 local q=io.popen("iw dev | awk '/Interface/ {print $2}'")
 if q then
  local names={}
  for line in q:lines() do if line:match("^[%w_.%-]+$") then names[#names+1]=line end end
  q:close()
  for _,name in ipairs(names) do
   local dump=io.popen("iw dev "..name.." station dump")
   if dump then
    for line in dump:lines() do
     local mac=line:match("^Station (%x%x:%x%x:%x%x:%x%x:%x%x:%x%x)")
     if mac then known[mac:lower()]=now end
    end
    dump:close()
   end
  end
 end
 local u=require("uci").cursor()
 u:foreach("passwall_smart","binding",function(b)
  for _,raw in ipairs({b.mac or "",b.mac2 or ""}) do
   local m=raw:lower()
   if not known[m] and seen[m] then known[m]=seen[m] end
  end
 end)
 seen=known
 local path="/var/run/tk-events/seen"
 local out=io.open(path..".tmp","w")
 if out then out:write(json.stringify(seen));out:close();os.rename(path..".tmp",path) end
end
local review,flowAt=nil,0
local function flowCheck(now)
 if now<flowAt then return end
 flowAt=now+60
 local function chain(name)
  local f=io.popen("nft -ny list chain inet fw4 "..name.." 2>/dev/null")
  if not f then return "" end
  local text=f:read("*a");f:close();return text or ""
 end
 local forward=chain("forward")
 if forward=="" then return end
 local accel=forward:find("flow add",1,true) or forward:find("flow offload",1,true)
 local function priority(text)return tonumber(text:match("hook forward priority%s+(%-?%d+)")) end
 local a,b=priority(forward),accel and priority(chain("tk_bound_forward"))
 observe("accel",not accel or (a and b and b<a or false),"流量加速与防直连顺序","检查通过","无法确认，请检查防火墙")
end
local function reason(i,code)
 if code=="dns" then return " DNS 异常" end
 local prefix=code=="relay" and " 中转" or code=="landing" and " 落地" or " 联网"
 local fs=require("nixio.fs")
 local file="/tmp/passwall-smart-inc-"..i..".log"
 local t=fs.stat(file,"mtime")
 local start=fs.stat(dir..i..".pid","mtime")
 if t and start and t>=start and os.time()-t>=0 and os.time()-t<60 then
  local f=io.open(file)
  if f then
   local size=f:seek("end") or 0;f:seek("set",math.max(0,size-4096))
   local text=(f:read(4096) or ""):lower();f:close()
   if text:find("authentication failed",1,true) or text:find("invalid username or password",1,true) then return prefix.."异常，近期日志出现认证失败" end
   if text:find("connection refused",1,true) then return prefix.."异常，连接被拒绝，请核对端口" end
  end
 end
 return prefix.."检测失败"
end
local base="/var/run/tk-events/"
local detail,errors,failSince,absent,online={},{},{},{},{}
local function track(node,i,code,now)
 local r=detail[i]
 if not r or r.node~=node then r={node=node};detail[i]=r end
 if code=="204" then
  if r.start then
   local f=io.open("/var/run/passwall-smart-probe/observe-"..i,"w")
   if f then f:write(tostring(now+60));f:close() end
   r.elapsed=math.max(0,now-r.start);r.recovered=now;r.start=nil;r.cause=nil
   return " 联网恢复，耗时 "..r.elapsed.." 秒"
  end
  return " 联网恢复"
 end
 if not r.start then
  r.start=now
  local t=errors[node] or {}
  if not t[#t] or now-t[#t]>=30 then t[#t+1]=now end
  errors[node]=t
 end
 r.cause=reason(i,code)
 return r.cause
end
local function visible(now)
 local up={}
 local f=io.popen("ip neigh show dev br-lan nud reachable 2>/dev/null")
 if f then
  for l in f:lines() do local m=l:match("lladdr ([%x:]+)");if m then up[m:lower()]=true end end
  f:close()
 end
 for m,t in pairs(seen) do if now>=t and now-t<=35 then up[m]=true end end
 return up
end
local function blocks(devices)
 local macs={}
 for m in pairs(devices) do
  if m:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") then macs[#macs+1]=m end
 end
 table.sort(macs)
 local f=io.popen("nft -ny list table inet tk_device_meter 2>/dev/null")
 if not f then return {} end
 local text=f:read("*a") or "";f:close()
 local counts,n={},0
 for m,p in text:gmatch("([%x:]+) counter packets (%d+)") do counts[m]=tonumber(p);n=n+1 end
 if #macs==n and (#macs>0 or text=="") then
  local good=true
  for _,m in ipairs(macs) do if not counts[m] then good=false end end
  if good then return counts end
 end
 local batch=text~="" and "delete table inet tk_device_meter\n" or ""
 if #macs>0 then
  batch=batch..'table inet tk_device_meter {\n set clients { type ether_addr; counter; elements = { '..table.concat(macs,", ")..' }; }\n'..
   ' chain forwarded { type filter hook forward priority -7; policy accept; iifname "br-lan" oifname != "br-lan" ether saddr @clients counter; }\n'..
   ' chain dns { type filter hook input priority -7; policy accept; iifname "br-lan" meta l4proto { tcp, udp } th dport 53 ether saddr @clients counter; }\n}\n'
 end
 local file=io.open(base.."meter.nft","w")
 if file then file:write(batch);file:close();os.execute("nft -f "..base.."meter.nft") end
 return {}
end
local prevCpu,high,logged={},0,0
local function resources(t)
 local raw=io.open("/proc/meminfo")
 if not raw then return end
 local mem=raw:read("*a");raw:close()
 local total,avail=tonumber(mem:match("MemTotal:%s*(%d+)")),tonumber(mem:match("MemAvailable:%s*(%d+)"))
 high=(total and avail and avail*10<total) and high+1 or 0
 if (high<2 and read("/var/run/passwall-smart-probe/cpu-high")~="1") or t-logged<60 and logged>0 then prevCpu={};return end
 local cpu,ram,cn,rn=0,0,"",""
 local stats={}
 for pid in require("nixio.fs").dir("/proc") do
  if pid:match("^%d+$") then
   local name,fields=read("/proc/"..pid.."/stat"):match("^%d+ %((.*)%) (.+)")
   if name then
    local a={};for x in fields:gmatch("%S+") do a[#a+1]=x end
    local ticks=tonumber(a[12])+tonumber(a[13])
    stats[pid]=ticks
    local label=name:gsub("[^%w_.%-]","").."#"..pid
    if prevCpu[pid] and ticks-prevCpu[pid]>cpu then cpu=ticks-prevCpu[pid];cn=label end
    if tonumber(a[22])>ram then ram=tonumber(a[22]);rn=label end
   end
  end
 end
 if next(prevCpu) then
  emit("bad","持续高占用 · CPU "..(cn~="" and cn or "待确认").." · 内存 "..rn)
  logged=t
 end
 prevCpu=stats
end
local function report(g,t)
 local now=os.time()
 local info={at=t,detail=detail,unstable={},online={},idle={}}
 local up=visible(now)
 local devices=g.devices or {}
 for m,state in pairs(devices) do
  if up[m] then
   absent[m]=nil;online[m]=online[m] or t;info.online[m]=math.floor(t-online[m])
  else
   online[m]=nil;absent[m]=absent[m] or t
   if t-absent[m]>=604800 then info.idle[m]=math.floor((t-absent[m])/86400) end
  end
  local err=g.error or state
  if err~="ok" and err~="waiting" then
   if not failSince[m] then emit("bad",m.." 防直连异常 · "..err);failSince[m]=t end
  elseif failSince[m] and err=="ok" then
   emit("ok",m.." 防直连已恢复，耗时 "..math.floor(t-failSince[m]).." 秒");failSince[m]=nil
  end
 end
 for _,map in ipairs({online,absent,failSince}) do for m in pairs(map) do if not devices[m] then map[m]=nil end end end
 for node,list in pairs(errors) do
  while list[1] and now-list[1]>1800 do table.remove(list,1) end
  if #list>=3 then info.unstable[node]=#list elseif #list==0 then errors[node]=nil end
 end
 if not g.error then info.blocks=blocks(devices) end
 local f=io.open(base.."insights.tmp","w")
 if f then f:write(json.stringify(info));f:close();os.rename(base.."insights.tmp",base.."insights") end
end
local function sample()
 local g=decode(read("/var/run/tk-guard/status"))
 local uptime=tonumber(read("/proc/uptime"):match("^%d+"))
 if uptime then flowCheck(uptime) end
 local fresh=uptime and g.at and uptime-g.at<=12
 observe("fresh",not not fresh,"防直连巡检","已恢复","状态待确认")
 if fresh then
  local ok=not g.error
  for _,r in pairs(g.devices or {}) do if r~="ok" and r~="waiting" then ok=false end end
  observe("guard",ok,"防直连保护","异常已解除","异常")
 end
 local h=read(dir.."config.hash")
 if h~="" and hash~=h then
  if hash then emit("info","代理配置已应用") end
  hash=h;labels={}
 end
 local switch=read("/var/run/tk-relay/last-event")
 if last and last~=switch and switch~="" then review={at=os.time(),relay=switch:match("^%S+")};emit("info","已发起自动中转切换") end
 last=switch
 for _,k in ipairs({"flow-warning","resource-warning"}) do
  local flag=read(dir..k)
  observe(k,flag=="" or flag=="0",k=="flow-warning" and "连接数" or "系统资源","恢复正常","占用过高")
 end
 if not labels or require("nixio.fs").access(dir.."pending") then return end
 local now=os.time()
 local checked,total=0,0
 local groups={}
 local active={}
 for i in read(dir.."ready"):gmatch("%d+") do
  local relayed=review and read(dir..i..".relay"):match("^1:")
  if relayed then total=total+1 end
  local node=read(dir..i..".node")
  local key="slot:"..i..":"..node
  active[key]=true
  local a,pid,port,code=read("/var/run/passwall-smart-probe/health-"..i):match("^(%d+) v7:(%d+):(%d+) (%S+)")
  if a and now-tonumber(a)<=90 and now>=tonumber(a) and pid==read(dir..i..".pid") and port==read(dir..i..".health_port") and
    (code=="204" or code=="landing" or code=="relay" or code=="dns" or code=="timeout" or code=="000") then
   if not labels[node] then
    local cursor=require("uci").cursor()
    local name=cursor:get("passwall",node,"remarks")
    labels[node]=type(name)=="string" and #name<=64 and not name:find("://",1,true) and name or ""
   end
   if relayed and code=="204" and tonumber(a)>review.at then checked=checked+1 end
   local msg=track(node,i,code,now)
   if code~="204" and prev[key]~=false then
    local kind=code=="relay" and "中转检测失败" or code=="dns" and "独立 DNS 异常" or code=="landing" and "落地检测失败" or "联网检测失败"
    groups[kind]=groups[kind] or {}
    table.insert(groups[kind],{i=i,key=key,node=node,msg=msg})
   else observe(key,code=="204",labels[node].." · 代理 "..i,msg,msg) end
  end
 end
 for kind,list in pairs(groups) do
  if #list>1 then
   local ids={}
   for _,item in ipairs(list) do prev[item.key]=false;ids[#ids+1]=item.i end
   emit("bad",kind.." · "..#list.." 台设备（代理 "..table.concat(ids,",").."）")
  else
   local item=list[1]
   observe(item.key,false,labels[item.node].." · 代理 "..item.i,"",item.msg)
  end
 end
 for i in read(dir.."failed"):gmatch("%d+") do
  local key="start:"..i
  active[key]=true
  observe(key,false,"代理 "..i,""," 启动失败")
 end
 if review then
  if require("uci").cursor():get("passwall_smart","relay","preproxy_node")~=review.relay then review=nil
  elseif total>0 and checked==total and read(dir.."failed")=="" then
   emit("ok","中转切换后复核通过，共 "..total.." 条通路");review=nil
  elseif now-review.at>=120 then
   emit("bad","中转切换后复核未全部通过，已验证 "..checked.." 条通路");review=nil
  end
 end
 for i,r in pairs(detail) do if not active["slot:"..i..":"..r.node] then detail[i]=nil end end
 if fresh then report(g,uptime) end
 for k in pairs(prev) do if (k:match("^slot:") or k:match("^start:")) and not active[k] then prev[k]=nil end end
end
emit("info","运行事件记录已启动")
while true do
 if read("/var/run/tk-events/clear")=="1" then
  history={};dirty=true;os.remove("/var/run/tk-events/clear")
 end
 pcall(resources,tonumber(read("/proc/uptime"):match("^%d+")))
 pcall(sampleSeen)
 local ok,err=pcall(sample)
 if not ok then io.stderr:write(tostring(err),"\n") end
 if dirty then
  local f=io.open(path..".tmp","w")
  if f then
   local wrote=f:write(json.stringify(history))
   if f:close() and wrote and os.rename(path..".tmp",path) then dirty=false end
  end
 end
 nx.nanosleep(5)
end
