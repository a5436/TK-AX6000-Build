module("luci.controller.tk_remote", package.seeall)

local http = require "luci.http"
local json = require "luci.jsonc"
local sys = require "luci.sys"

function index()
  local page = entry({"admin", "tk_remote"}, view("tk/remote"), _("远程管理"), 6)
  page.dependent = false
  page.acl_depends = { "luci-mod-system-flash" }
  local previous = entry({"admin", "system", "tk_remote"}, alias("admin", "tk_remote"))
  previous.dependent = false
  previous.acl_depends = { "luci-mod-system-flash" }
  for _, route in ipairs({{"tk_remote_status", "remote_status"}, {"tk_remote_action", "remote_action"}}) do
    local endpoint = entry({"admin", route[1]}, call(route[2]))
    endpoint.leaf = true
    endpoint.acl_depends = { "luci-mod-system-flash" }
  end
end

local function reply(value)
  http.prepare_content("application/json")
  http.write(json.stringify(value))
end

local function owner()
  if require("luci.controller.tk_crossborder").current_user() == "root" then return true end
  http.status(403, "Forbidden")
  reply({error = "仅 root 可以管理远程访问"})
  return false
end

local function read(path)
  local f = io.open(path, "r")
  if not f then return "" end
  local value = f:read("*a") or ""
  f:close()
  return value
end

local function status()
  local data = json.parse(sys.exec("tailscale status --json 2>/dev/null")) or {}
  local preferences = json.parse(sys.exec("tailscale debug prefs 2>/dev/null")) or {}
  local node = data.Self or {}
  local address
  for _, ip in ipairs(data.TailscaleIPs or node.TailscaleIPs or {}) do
    if ip:match("^%d+%.%d+%.%d+%.%d+$") then address = ip; break end
  end
  local log = read("/tmp/tk-tailscale-login.log")
  local url = data.AuthURL
  if not url or url == "" then url = log:match("(https://login%.tailscale%.com/a/[%w%-]+)") or "" end
  if not url:match("^https://login%.tailscale%.com/a/[%w%-]+$") then url = "" end
  local state = data.BackendState or "Stopped"
  local mac = read("/sys/class/net/br-lan/address"):gsub("[^%x]", ""):upper()
  local hostname = preferences.Hostname
  if not hostname or hostname == "" then hostname = node.HostName end
  if not hostname or hostname == "" then hostname = "TK-AX6000-" .. mac:sub(-6) end
  return {
    installed = require("nixio.fs").access("/usr/sbin/tailscale"),
    state = state,
    hostname = hostname,
    ip = address or "",
    access_url = address and ("https://" .. address .. ":666") or "",
    auth_url = state == "Running" and "" or url,
    job_busy = require("nixio.fs").access("/tmp/tk-tailscale-action.lock"),
    message = url == "" and log:find("Error:", 1, true) and "授权命令未完成，请检查设备网络后重试。" or ""
  }
end

function remote_status()
  if not owner() then return end
  reply(status())
end

function remote_action()
  if not owner() then return end
  local dispatcher = require "luci.dispatcher"
  if http.getenv("REQUEST_METHOD") ~= "POST" then
    http.status(405, "Method Not Allowed")
    reply({error = "请通过页面按钮提交"})
    return
  end
  local token = dispatcher.context and dispatcher.context.authtoken
  if not token or http.formvalue("token") ~= token then
    http.status(403, "Forbidden")
    reply({error = "会话已失效，请刷新页面"})
    return
  end
  local action = http.formvalue("action")
  if action ~= "login" and action ~= "name" then reply({error = "未知操作"}); return end
  local hostname = http.formvalue("hostname") or ""
  if #hostname < 1 or #hostname > 63 or not hostname:match("^[%w][%w%-]*$") or hostname:sub(-1) == "-" then
    reply({error = "设备名称请使用 1–63 个英文字母、数字或连字符，首尾不能是连字符。"})
    return
  end
  if not require("nixio.fs").access("/usr/sbin/tailscale") then reply({error = "固件未安装 Tailscale"}); return end
  if action == "login" and status().state == "Running" then reply({error = "设备已完成授权"}); return end
  if sys.call("pidof tailscaled >/dev/null") ~= 0 and sys.call("/etc/init.d/tailscale start >/dev/null 2>&1") ~= 0 then
    reply({error = "无法启动 Tailscale 服务"})
    return
  end
  if sys.call("mkdir /tmp/tk-tailscale-action.lock 2>/dev/null") ~= 0 then reply({error = "操作正在进行，请稍候"}); return end
  -- A bounded child publishes the authorization URL while the page polls.
  local command = action == "name" and ("tailscale set --hostname=" .. hostname) or
    ("tailscale up --timeout=12s --accept-dns=false --accept-routes=false --netfilter-mode=off --ssh=false --hostname=" .. hostname)
  local code = sys.call("umask 077; (trap 'rmdir /tmp/tk-tailscale-action.lock' EXIT; " ..
    "timeout 20 " .. command .. ") </dev/null >/tmp/tk-tailscale-login.log 2>&1 &")
  if code ~= 0 then
    sys.call("rmdir /tmp/tk-tailscale-action.lock 2>/dev/null")
    reply({error = "无法启动操作，请重试"})
    return
  end
  reply({ok = true})
end
