-- Only query the dedicated DNS inbound. Never consult the system resolver.
local function test()
local nx=require "nixio"
local port=tonumber(arg[1])
assert(port and port>14050 and port<16500)
local sock=assert(nx.socket("inet","dgram"))
local poll={{fd=sock,events=nx.poll_flags("in")}}
assert(sock:connect("127.0.0.1",port))
local id=string.char(nx.getpid()%256,os.time()%256)
local function word(s,i)
 local a,b=s:byte(i,i+1);return a*256+b
end
local function skip(s,i)
 for _=1,128 do
  local n=s:byte(i)
  if n==0 then return i+1 end
  if n>=192 then return i+2 end
  assert(n<64);i=i+1+n
 end
 error("name")
end
for _,name in ipairs({"\3www\7gstatic\3com","\2cp\10cloudflare\3com"}) do
 local q=name.."\0\0\1\0\1"
 local data=id.."\1\0\0\1\0\0\0\0\0\0"..q
 assert(sock:send(data))
 local s
 if (nx.poll(poll,3000) or 0)>0 then s=sock:recv(4096) end
 if s and #s>=#data and s:sub(1,2)==id and s:byte(3)>=128 and s:byte(4)%16==0 and
    word(s,5)==1 and s:sub(13,#data):lower()==q then
  local i=#data+1
  for _=1,word(s,7) do
   i=skip(s,i)
   local size=word(s,i+8)
   if word(s,i)==1 and word(s,i+2)==1 and size==4 and #s>=i+13 then return true end
   i=i+10+size
  end
 end
end
return false
end
local ok,result=pcall(test)
os.exit(not ok and 2 or (result and 0 or 1))
