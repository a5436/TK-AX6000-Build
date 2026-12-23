-- One aggregate sample per second. Exclude idle and IO wait, don't count guest twice.
local path="/var/run/passwall-smart-probe/cpu-high"
local function sample()
 local f=io.open("/proc/stat")
 if not f then return end
 local line=f:read("*l");f:close()
 local t,idle,n=0,0,0
 for v in (line or ""):gmatch("%d+") do
  n=n+1
  if n>8 then break end
  t=t+tonumber(v)
  if n==4 or n==5 then idle=idle+tonumber(v) end
 end
 if n>=5 then return t,idle end
end
local function update(state,pct)
 state.hot=pct and pct>=90 and state.hot+1 or 0
 state.cool=pct and pct<=75 and state.cool+1 or 0
 if state.hot>=5 then state.active=true elseif state.cool>=5 then state.active=false end
end
local state={hot=0,cool=0,active=false}
local t,i=sample()
os.remove(path)
while true do
 os.execute("sleep 1")
 local a,b=sample()
 local valid=t and a and a>t and b>=i
 update(state,valid and 100*(a-t-b+i)/(a-t) or nil)
 if state.active then
  local f=io.open(path,"w");if f then f:write("1");f:close() end
 elseif state.cool==5 then os.remove(path) end
 t,i=a,b
end
