-- Bounded RAM-only state; no addresses, node credentials or packet data.
local dir="/var/run/passwall-smart-incremental/"
local function read(path)
  local f=io.open(path); if not f then return "" end
  local s=f:read("*a");f:close();return s
end
local function save(path,s)
  local f=io.open(path..".tmp","w");if not f then return end
  if f:write(s) and f:close() then os.rename(path..".tmp",path) end
end
local now=math.floor(tonumber(read("/proc/uptime"):match("[%d.]+")) or 0)
local prev,rows,events={},{},{}
for i,p,b,t,v,n,a in read(dir.."audit"):gmatch("(%d+) (%d+) (%d+) (%d+) (%d+) (%d+) (%w+)") do
 prev[i]={pid=p,base=tonumber(b),at=tonumber(t),last=tonumber(v),growth=tonumber(n),state=a}
end
local function record(i,p,b,t,v,n,a)
 local old=prev[i] and prev[i].state
 if old~=a and (old or a~="ok") then
  events[#events+1]=os.date("%Y-%m-%d %H:%M:%S").." slot="..i.." "..(old or "new").." -> "..a.." rss_kb="..v
 end
 rows[#rows+1]=table.concat({i,p,b,t,v,n,a}," ")
end
for i in read(dir.."ready"):gmatch("%d+") do
 local p=read(dir..i..".pid"):match("^%d+")
 if p then
  local v=tonumber(read("/proc/"..p.."/status"):match("VmRSS:%s*(%d+)"))
  local r=prev[i]
  local a="missing"
  if v then
   if not r or r.pid~=p or r.base==0 then r={base=v,at=now,last=v,growth=0} end
   if now-r.at>=55 then
    r.growth=v>r.last+256 and r.growth+1 or 0
    r.last=v;r.at=now;r.base=math.min(r.base,v)
   end
   a=((r.growth>=3 or r.state=="memory") and v>=r.base+16384) and "memory" or "ok"
   record(i,p,r.base,r.at,r.last,r.growth,a)
  else record(i,p,0,now,0,0,a) end
 end
end
for i in read(dir.."failed"):gmatch("%d+") do record(i,0,0,now,0,0,"failed") end
local count=tonumber(read("/proc/sys/net/netfilter/nf_conntrack_count"))
local limit=tonumber(read("/proc/sys/net/netfilter/nf_conntrack_max"))
if count and limit and limit>0 then
 local pressure=read(dir.."flow-warning")=="1"
 local high=count*100>=limit*(pressure and 75 or 85)
 if high~=pressure then
  events[#events+1]=os.date("%Y-%m-%d %H:%M:%S").." conntrack "..(high and "high " or "recovered ")..count.."/"..limit
  save(dir.."flow-warning",high and "1" or "0")
  os.execute("logger -t tk-proxy 'Connection table "..(high and "high " or "recovered ")..count.."/"..limit.."'")
 end
 save(dir.."flow-count",count.." "..limit.."\n")
end
-- Only report duplicates. A live replacement must never be killed on PID count alone.
local last=tonumber(read(dir.."resources"):match("^%d+"))
local due=not last or now-last>=300 or now<last
local zombies=0
local scan=io.popen("ls -1 /proc 2>/dev/null")
local counts,dups={},{}
if scan then
 for id in scan:lines() do
   if due and id:match("^%d+$") and read("/proc/"..id.."/stat"):match("%) Z ") then zombies=zombies+1 end
   if id:match("^%d+$") and read("/proc/"..id.."/comm"):match("^xray%s*$") then
     local cmd=read("/proc/"..id.."/cmdline"):gsub("%z"," ")
     local slot=cmd:match("xray run %-c /etc/passwall%-smart/incremental/binding%-(%d+)%.json ")
     if slot then counts[slot]=(counts[slot] or 0)+1 end
   end
 end
 scan:close()
end
for i,n in pairs(counts) do if n>1 then dups[#dups+1]=i end end
table.sort(dups)
local list=table.concat(dups,",")
if list~=read(dir.."duplicates") then
 save(dir.."duplicates",list)
 events[#events+1]=os.date("%Y-%m-%d %H:%M:%S").." duplicate slots="..(list~="" and list or "none")
end
save(dir.."audit",table.concat(rows,"\n"))
if due and scan then
 local used,unused,max=read("/proc/sys/fs/file-nr"):match("(%d+)%s+(%d+)%s+(%d+)")
 if max and tonumber(max)>0 then
  local fd=math.floor((used-unused)*100/max)
  local df=io.popen("df -Pk /tmp 2>/dev/null")
  local tmp=df and tonumber(df:read("*a"):match("(%d+)%%")) or nil
  if df then df:close() end
  local flag=(fd>=85 and "fd " or "")..(zombies>=5 and "zombies " or "")..(tmp and tmp>=90 and "tmp " or "")
  if flag~=read(dir.."resource-warning") then
   save(dir.."resource-warning",flag)
   events[#events+1]=os.date("%Y-%m-%d %H:%M:%S").." resources "..(flag=="" and "recovered" or flag)
  end
  save(dir.."resources",now.." fd_pct="..fd.." zombies="..zombies.." tmp_pct="..(tmp or "unknown"))
 end
end
if #events>0 then
 local log=dir.."events.log"
 local s=read(log)..table.concat(events,"\n").."\n"
 if #s>32768 then s=s:sub(-32768):gsub("^[^\n]*\n","") end
 save(log,s)
end
