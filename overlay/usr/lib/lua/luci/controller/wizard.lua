module("luci.controller.wizard", package.seeall)

-- my-default-settings ships this controller even without luci-app-wizard.
-- Keep its default-login endpoint, using the TK overview without a second
-- titled Home item or a redirect to the absent stock dashboard.
function index()
  entry({"admin", "index"}, call("landing_page"), nil, 0).dependent = false
  local admin = node("admin")
  if admin then admin.target = call("landing_page") end
end

function landing_page()
  require("luci.http").redirect(luci.dispatcher.build_url("admin", "overview"))
end
