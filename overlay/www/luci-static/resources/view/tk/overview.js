// The overview is a JS view rather than a template: this LuCI is a single-page
// app, and HTML from a template action is inserted through innerHTML, where
// scripts never run. Everything is built here, and the framework's poll module
// drives the refresh.
//
// Two conventions this file follows, both learned from the stock views:
//   - no `this` in the view methods, only module-scope functions;
//   - SVG through createElementNS, never E(), which makes HTML elements.
'use strict';
'require view';
'require poll';
'require rpc';

var RING_R = 52;
var CIRC = 2 * Math.PI * RING_R;
var POLL_INTERVAL = 2;
var SVG_NS = 'http://www.w3.org/2000/svg';
var STYLE = `
@media(min-width:1000px){
 #tk-dash .tk-proxy .tk-tbl :is(th,td):last-child:not([colspan]) {width:250px}
}
#tk-dash .tk-proxy td button.tk-chip {height:28px;line-height:18px;padding:4px 8px;vertical-align:middle;margin-block:2px;font-size:12px}
.tk-proxy .tk-chip.tk-chip-guard.tk-g-fault{background:#41232f!important;border-color:#9f4455!important;color:#ffabb4!important}
.tk-proxy .tk-chip.tk-chip-guard.tk-g-pending{background:#40321c!important;border-color:#876931!important;color:#ffda80!important}
.tk-proxy .tk-chip.tk-chip-guard.tk-g-idle{background:#242d39!important;color:#c1cada!important;border-color:#42516a!important}
.tk-proxy button.tk-chip-guard{cursor:pointer;margin:0;height:auto;box-shadow:none;text-transform:none}
#tk-guard-details[hidden]{display:none!important}
#tk-guard-details:not([hidden]){display:grid;gap:6px;max-height:190px;overflow:auto;padding:10px 14px;margin:10px 0;border-radius:9px;background:#141b25;font-size:14px;color:#ffabb4}
#tk-guard-details .tk-g-wait{color:#ffda80}
#tk-guard-details .tk-g-alert{color:#ffabb4}
#tk-guard-details a:hover,#tk-guard-details a:focus-visible{text-decoration:underline}

#tk-dash {
  --panel:#19212d; --edge:#2b3849; --muted:#9dacbf; --mint:#5be1cc; --blue:#88aaff; --error:#ff929a;
  font:14px/1.45 "Segoe UI","Microsoft YaHei",sans-serif;
  color:#edf4fb; width:100%; font-variant-numeric:tabular-nums;
  display:grid!important; grid-template-columns:minmax(0,0.89fr) minmax(0,1.11fr); gap:16px;
}
#tk-dash * { box-sizing:border-box }
#tk-dash > * { min-width:0; margin:0 }
#tk-dash .tk-topbar,#tk-dash .tk-proxy,#tk-dash .local-devices,#tk-dash .tk-err { grid-column:1/-1 }
#tk-dash .tk-topbar,#tk-dash .tk-sec-head,#tk-dash .tk-chips,#tk-dash .tk-chip,#tk-dash .tk-pill,#tk-dash .tk-glabel,#tk-dash .tk-wifi-network,#tk-dash h3,#tk-dash .k,#tk-dash .stamp,#tk-dash .ident { display:flex;align-items:center;gap:9px }
#tk-dash .tk-topbar { padding:0 0 5px;gap:15px;justify-content:flex-start }
#tk-dash h2,#tk-dash h3 { background:none!important;border:0!important;padding:0!important;margin:0!important;width:auto;box-shadow:none;color:#f4f8ff;letter-spacing:.015em }
#tk-dash h2 {font-size:27px;line-height:1.4;font-weight:750}
#tk-dash h3 {font-size:17px;font-weight:650;white-space:nowrap;line-height:26px}
#tk-dash .symbol { width:19px;height:19px;flex:none;stroke:currentColor;fill:none;stroke-width:1.8;stroke-linecap:round;stroke-linejoin:round;color:var(--mint) }
#tk-dash .stamp {margin-left:auto;color:var(--muted);font-size:13px}
#tk-dash .stamp .symbol {width:16px;height:16px;color:inherit}
#tk-dash .tk-card { height:100%;border:1px solid var(--edge);border-radius:15px;background:var(--panel);box-shadow:0 3px 12px #050b121c;padding:0;overflow:hidden }
#tk-dash .tk-sec-head {padding:16px 21px;flex-wrap:wrap;gap:10px 16px;margin:0;justify-content:flex-start}
#tk-dash .tk-sec-head .aux {color:var(--muted);font-size:13px;margin-left:auto}
#tk-dash .tk-sec-head .aux b {color:#dce8f5;font-weight:600}
#tk-dash .tk-chip,#tk-dash .tk-pill {width:fit-content;max-width:100%;white-space:normal;overflow-wrap:anywhere;display:inline-flex;border-radius:7px;gap:6px;font-weight:600;color:#83eac1;background:#13382f;border:1px solid #245146;line-height:20px;padding:4px 10px;font-size:13px}
#tk-dash .tk-pill {padding:2px 9px;font-size:13px;border-radius:20px;border:0}
#tk-dash .tk-system-net:before,#tk-dash .tk-pill:before,#tk-dash .dot {content:"";width:6px;height:6px;flex:none;border-radius:50%;background:currentColor;box-shadow:0 0 9px currentColor}
#tk-dash .tk-chips {margin:0;flex-wrap:wrap;min-width:0;gap:7px}
#tk-dash .tk-chip.tk-chip-running {color:#6ee9da;background:#133737;border-color:#255053}
#tk-dash .tk-chip.tk-chip-relay {color:#ccbcff;background:#302a48;border-color:#494064}
#tk-dash .tk-chip.tk-chip-bound,#tk-dash .local-devices .tk-chip {color:#accaff;background:#202f49;border-color:#304664}
#tk-dash .tk-chip b {font-weight:600;color:inherit}
#tk-dash .tk-chip.warn,#tk-dash .tk-pill.warn {color:var(--error);background:#41232f;border-color:#723845}
#tk-dash .tk-chip.off {color:#c9d2e2;background:#263142;border-color:#34435b}
#tk-dash .tk-chip.tk-unknown,#tk-dash .tk-pill.tk-unknown {color:#ffda80!important;background:#40321c!important;border-color:#876931!important}
#tk-dash .tk-err {color:var(--error);font-size:14px}
#tk-dash [hidden] {display:none!important}
#tk-dash .system .tk-card,#tk-dash .traffic .tk-card {display:flex;flex-direction:column;background:linear-gradient(125deg,#1b2533,#18202c 90%)}
#tk-dash .tk-gauges {display:grid;grid-template-columns:repeat(3,minmax(0,1fr));padding:4px 12px 16px;gap:0;align-items:center;flex:1}
#tk-dash .tk-gauge {display:flex;position:relative;flex-direction:column;align-items:center;justify-content:center;gap:8px;background:none;border:0;padding:0;min-width:0}
#tk-dash .tk-gauge + .tk-gauge:before {content:"";position:absolute;left:0;top:19%;bottom:19%;width:1px;background:var(--edge)}
#tk-dash .dial {width:clamp(84px,7.5vw,116px);max-width:90%;position:relative;aspect-ratio:1}
#tk-dash .tk-ring {display:block;width:100%;height:100%;transform:rotate(-90deg)}
#tk-dash .tk-arc,#tk-dash .tk-track {fill:none;stroke-width:7.5;stroke-linecap:round}
#tk-dash .tk-track {stroke:#303d50}
#tk-dash .tk-arc {transition:stroke-dashoffset .6s ease}
#tk-dash .tk-gval {position:absolute;inset:0;display:grid;place-items:center;font-size:clamp(19px,1.65vw,28px);font-weight:650;letter-spacing:-.03em}
#tk-dash .tk-glabel {color:#c4d1e3;gap:6px;justify-content:center;font-size:14px;white-space:nowrap}
#tk-dash .tk-gicon {width:16px;height:16px}
#tk-dash .tk-system-facts {margin:0 20px;border-top:1px solid var(--edge);padding:13px 0;display:flex;align-items:center;flex-wrap:wrap;color:var(--muted);gap:8px 16px;font-size:13px}
#tk-dash .tk-system-facts b {color:#d6e2f3;font-weight:600}
#tk-dash .tk-storage-facts {display:flex;flex-wrap:wrap;gap:6px 16px}
#tk-dash .tk-storage-facts > span {white-space:nowrap}
#tk-dash .tk-wifi-networks {display:flex;flex-wrap:wrap;list-style:none;margin:0;padding:0;gap:6px}
#tk-dash #tk-wifi-summary {min-width:0;max-width:100%;margin-right:auto}
#tk-dash .tk-wifi-network {gap:8px;flex-wrap:wrap;margin:0}
#tk-dash .tk-wifi-ssid,#tk-dash .tk-wifi-band {font-weight:600;font-size:13px;line-height:20px;padding:1px 7px;border-radius:6px}
#tk-dash .tk-wifi-ssid {color:#8aece2;border:1px solid #2b6364;background:#143638}
#tk-dash .tk-wifi-band {color:#a8c6ff;background:#233552;border:0}
#tk-dash .tk-wifi-channel {color:#ffc882}
#tk-dash .tk-wifi-clients {color:#79dfaf}
#tk-dash .tk-flows {display:grid;grid-template-columns:repeat(4,minmax(0,1fr));padding:1px 21px 10px;gap:12px}
#tk-dash .tk-flow {min-width:0}
#tk-dash .tk-flow .k {font-size:13px;color:var(--muted);gap:7px}
#tk-dash .tk-flow .v {font-size:clamp(17px,1.43vw,25px);font-weight:650;white-space:nowrap;letter-spacing:-.02em;margin-top:4px}
#tk-dash .down .v {color:var(--mint)}
#tk-dash .up .v {color:var(--blue)}
#tk-dash .down .k:before,#tk-dash .up .k:before {content:"";background:var(--mint);width:12px;height:3px;border-radius:2px}
#tk-dash .up .k:before {background:var(--blue)}
#tk-dash .plot {margin:8px 22px 15px;position:relative;flex:1;min-height:110px}
#tk-dash .plot canvas {position:absolute;width:100%;height:100%;inset:0}
#tk-dash #tk-issues {display:flex;align-items:center;gap:9px;color:#c3cfe0;box-shadow:none;cursor:pointer;background:none;border:0;margin:0 0 0 auto;padding:5px 0;font-size:13px;height:auto;line-height:20px;white-space:nowrap}
#tk-dash #tk-issues:before {content:"";box-sizing:border-box;width:30px;height:18px;border-radius:12px;background:radial-gradient(circle at 9px center,#c4ccdb 5px,transparent 6px),#39485c}
#tk-dash #tk-issues[aria-pressed=true]:before {background:radial-gradient(circle at 21px center,#12312f 5px,transparent 6px),var(--mint)}
#tk-dash #tk-issues:focus-visible {outline:2px solid var(--mint);outline-offset:3px}
#tk-dash .table-area {overflow:auto;max-height:490px}
#tk-dash table.tk-tbl {width:100%;margin:0!important;border:0;border-spacing:0;border-collapse:separate;text-align:left;table-layout:fixed;font-size:14px}
#tk-dash .tk-tbl :is(th,td) {padding:11px 22px;line-height:23px;height:auto;vertical-align:middle;text-align:left;color:#d9e4f3;overflow-wrap:anywhere;border:0;white-space:normal;background:transparent}
#tk-dash .tk-tbl thead th {position:sticky;top:0;z-index:1;background:#222d3d;color:#acbbd0;font-size:13px;font-weight:500;padding-block:8px}
#tk-dash .tk-tbl tbody tr {background:transparent}
#tk-dash .tk-tbl tbody tr+tr td {border-top:1px solid #293445}
#tk-dash .tk-tbl tbody tr:hover td {background:#202e40}
#tk-dash .tk-tbl tbody td:nth-child(2) {color:#aebed3;font:13px/22px Consolas,monospace;letter-spacing:.02em}
#tk-dash .tk-tbl tbody td:first-child {font-weight:550;color:#edf3ff}
#tk-dash .tk-tbl :is(th,td).tk-num {text-align:right}
#tk-dash .tk-tbl :is(th,td):last-child:not([colspan]) {width:14%;text-align:center}
#tk-dash .tk-tbl th:nth-child(2) {width:24%}
#tk-dash .tk-exit {color:#8fdded;font-variant-numeric:tabular-nums}
#tk-dash .local-devices .tk-tbl th:nth-child(2) {width:20%}
#tk-dash .ident .symbol {color:#91aaca;width:17px;height:17px}
#tk-dash .ident span {min-width:0;overflow-wrap:anywhere}
#tk-dash .tk-empty {display:block;padding:16px;text-align:center;color:var(--muted);font-weight:400}
@media(max-width:1280px){
 #tk-dash {grid-template-columns:minmax(0,1fr)}
 #tk-dash .plot {min-height:120px}
 #tk-dash .tk-tbl :is(th,td) {padding-inline:14px}
}
@media(max-width:850px){
 #tk-dash .local-devices .tk-tbl {min-width:790px}
 #tk-dash .tk-proxy .tk-tbl {min-width:585px}
}
@media(max-width:650px){
 #tk-dash {gap:12px}
 #tk-dash .tk-topbar {gap:9px}
 #tk-dash .tk-sec-head {padding:13px 14px;gap:10px}
 #tk-dash .tk-system-facts {margin:0 13px}
 #tk-dash .tk-chips {order:3;width:100%}
 #tk-dash .tk-gauges {padding-inline:3px}
 #tk-dash .tk-glabel {font-size:12px;gap:3px}
 #tk-dash .tk-gicon {width:12px}
 #tk-dash .tk-flows {padding-inline:12px;gap:5px}
 #tk-dash .tk-flow .k {font-size:12px;gap:3px}
 #tk-dash .tk-flow .v {font-size:clamp(11px,3.4vw,17px);white-space:normal}
 #tk-dash .plot {margin-inline:14px}
 #tk-dash .stamp {font-size:12px}
 #tk-dash .tk-tbl :is(th,td) {padding-inline:10px}
}
#tk-dash .traffic {position:relative}
#tk-dash #tk-heavy {position:absolute;z-index:10;top:49px;right:12px;width:min(490px,calc(100% - 24px));max-height:calc(100% - 64px);overflow:auto;border:1px solid #42536a;border-radius:12px;padding:7px 14px;background:#101a29f7;box-shadow:0 8px 24px #05081170}
#tk-dash #tk-heavy[hidden]{display:none!important}
#tk-dash .tk-heavy-row {display:grid;grid-template-columns:minmax(0,1fr) 95px 95px;gap:6px;align-items:center;padding:9px 0;font-size:13px}
#tk-dash .tk-heavy-row+.tk-heavy-row {border-top:1px solid #303c50}
#tk-dash .tk-heavy-row span {overflow-wrap:anywhere}
#tk-dash .tk-heavy-row b:nth-child(2){color:#60e5ca;text-align:right}
#tk-dash .tk-heavy-row b:last-child{color:#92acff;text-align:right}
@media(max-width:650px){#tk-dash .tk-heavy-row{grid-template-columns:minmax(0,1fr) 72px 72px;font-size:11px}}
#tk-dash .tk-events {grid-column:1/-1}
#tk-dash .tk-events .tk-card {display:flex;flex-direction:column;background:linear-gradient(125deg,#1b2533,#18202c 90%)}
#tk-dash #tk-event-list {flex:1;display:grid;grid-template-rows:repeat(5,minmax(36px,1fr));padding:0 20px 12px}
#tk-dash .tk-event {display:flex;align-items:center;gap:12px;font-size:14px;min-width:0}
#tk-dash .tk-event+.tk-event {border-top:1px solid var(--edge)}
#tk-dash .tk-event time {color:var(--muted);font-size:13px}
#tk-dash .tk-event span {white-space:nowrap;text-overflow:ellipsis;overflow:hidden}
#tk-dash .tk-event i {flex:none;width:7px;height:7px;border-radius:50%;background:#8aaeff}
#tk-dash .tk-event.ok i {background:#59e6ba}
#tk-dash .tk-event.bad i {background:#ff748a}
@media(min-width:1800px){
 #tk-dash {grid-template-columns:minmax(0,32fr) minmax(0,40fr) minmax(0,28fr)}
 #tk-dash .tk-events {grid-column:auto}
}
@media(prefers-reduced-motion:reduce){#tk-dash .tk-arc{transition:none}}

@media(max-width:650px){
 #tk-dash .tk-proxy table.tk-tbl {min-width:0;display:block}
 #tk-dash .tk-proxy thead {display:none}
 #tk-dash .tk-proxy tbody {display:block}
 #tk-dash .tk-proxy tbody tr {display:grid;grid-template-columns:minmax(0,1fr) minmax(64px,auto) 60px;gap:3px 8px;align-items:center;padding:10px 13px;border-top:1px solid var(--edge)}
 #tk-dash .tk-proxy tbody tr td {display:block;padding:0;width:auto;border:0;font-size:13px}
 #tk-dash .tk-proxy tbody tr td:nth-child(2) {grid-column:1/3;grid-row:2;font-size:12px}
 #tk-dash .tk-proxy tbody tr td.tk-exit {grid-column:1/3;grid-row:3}
 #tk-dash .tk-exit:before {content:"出口 IP　";color:#99b2cc}
 #tk-dash .tk-proxy tbody tr td:nth-child(3) {grid-row:1;grid-column:2;max-width:105px;color:#b5ceff}
 #tk-dash .tk-proxy tbody tr td:last-child:not([colspan]) {grid-column:3;grid-row:1/4;text-align:right;width:100%}
 #tk-dash .tk-proxy .tk-pill {white-space:nowrap;padding-inline:7px}
 #tk-dash .tk-proxy tbody tr td[colspan] {grid-column:1/-1}
}

`;

var ICON_CPU = 'M9 2v2H7a3 3 0 0 0-3 3v2H2v2h2v2H2v2h2v2a3 3 0 0 0 3 3h2v2h2v-2h2v2h2v-2h2a3 3 0 0 0 3-3v-2h2v-2h-2v-2h2V9h-2V7a3 3 0 0 0-3-3h-2V2h-2v2h-2V2H9zm0 5h6a2 2 0 0 1 2 2v6a2 2 0 0 1-2 2H9a2 2 0 0 1-2-2V9a2 2 0 0 1 2-2zm1 2v6h4V9h-4z';
var ICON_TEMP = 'M12 2a3 3 0 0 0-3 3v7.1a5 5 0 1 0 6 0V5a3 3 0 0 0-3-3zm0 2a1 1 0 0 1 1 1v8.2l.5.3a3 3 0 1 1-3 0l.5-.3V5a1 1 0 0 1 1-1z';
var ICON_MEM = 'M13 2 4 14h6l-1 8 9-12h-6l1-8z';

var prev = null;

function svgEl(tag, attrs, children) {
	var el = document.createElementNS(SVG_NS, tag);
	Object.keys(attrs || {}).forEach(function(k) { el.setAttribute(k, attrs[k]); });
	(children || []).forEach(function(c) { el.appendChild(c); });
	return el;
}


function ensureStyle() {
	if (document.getElementById('tk-overview-style'))
		return;
	document.head.appendChild(E('style', { 'type': 'text/css', 'id': 'tk-overview-style' }, [STYLE]));
}

function fmtSize(v) {
	v = Number(v) || 0;
	if (v >= 1073741824) return (v / 1073741824).toFixed(2) + ' GB';
	if (v >= 1048576) return (v / 1048576).toFixed(1) + ' MB';
	if (v >= 1024) return (v / 1024).toFixed(1) + ' KB';
	return Math.round(v) + ' B';
}

function fmtDuration(sec) {
	sec = Number(sec) || 0;
	var d = Math.floor(sec / 86400),
	    h = Math.floor(sec % 86400 / 3600),
	    m = Math.floor(sec % 3600 / 60);
	if (d > 0) return '%d 天 %d 小时 %d 分'.format(d, h, m);
	if (h > 0) return '%d 小时 %d 分'.format(h, m);
	return '%d 分'.format(m);
}

function fetchStatus() {
	var ac=new AbortController(), timer=setTimeout(function(){ac.abort()},6000);
 return fetch(L.url('admin', 'tk_status')+'?live=1', { signal:ac.signal, credentials: 'same-origin', cache: 'no-store' })
		.then(function(res) { return res.ok ? res.json() : { error: 'HTTP ' + res.status }; })
		.then(function(d){
   if(!d || d.error || !d.proxy || !Array.isArray(d.proxy.bindings)) return {error:'invalid status'};
   return d;
  }).catch(function(err) { return { error: String(err) }; })
  .finally(function(){clearTimeout(timer)});
}

var heldRates=new Map();
var trafficSamples=new Map(),heavy=[],samplesReady=false;
function keepRate(row,now){
 var id=row.mac.toLowerCase(),old=heldRates.get(id);
 if(!old&&row.total<51200)return false;
 var since=row.total<30720?(old&&old.since!=null?old.since:now):null;
 if(since!=null&&now-since>=6){heldRates.delete(id);return false}
 heldRates.set(id,{since:since});return true;
}
function measureDevices(d){
 var now=d.sample_time,next=new Map(),seen=new Set(),active=[],total={down:0,up:0};
 samplesReady=false;
 (d.client_list||[]).forEach(function(c){
  var k=c.mac.toLowerCase(),w=(d.stations||{})[k],rate=(d.live_rates||{})[k];
  if(seen.has(k))return;
  seen.add(k);
  if(w&&Number.isFinite(w.down)&&Number.isFinite(w.up)){
   var old=trafficSamples.get(k);
   next.set(k,{time:now,down:w.down,up:w.up,iface:w.iface,age:w.age});
   if(old&&old.iface===w.iface&&now>old.time&&now-old.time<=6&&w.down>=old.down&&w.up>=old.up&&!(w.age<old.age)){
    rate={down:(w.down-old.down)/(now-old.time),up:(w.up-old.up)/(now-old.time)};
   }
  }
  if(!rate||!Number.isFinite(rate.down)||!Number.isFinite(rate.up)){heldRates.delete(k);return}
  samplesReady=true;
  total.down+=rate.down;total.up+=rate.up;
  var row={mac:c.mac,name:c.name,ip:c.ip,down:rate.down,up:rate.up,total:rate.down+rate.up};
  if(keepRate(row,now))active.push(row);
 });
 heldRates.forEach(function(_,id){if(!seen.has(id))heldRates.delete(id)});
 heavy=active.sort(function(a,b){return b.total-a.total});trafficSamples=next;
 return total;
}
function showDevices(){
 var box=document.getElementById('tk-heavy');if(!box||box.hidden)return;
 var items=[E('div',{'class':'tk-heavy-row'},[E('b',{title:'总速率包含所有已采样设备，单台合计达到 50 KB/s 显示，持续 6 秒低于 30 KB/s 隐藏'},['主要设备 · 同步显示']),E('b',{},['↓ 下载']),E('b',{},['↑ 上传'])])];
 if(!heavy.length)items.push(E('div',{'class':'tk-empty'},[samplesReady?'暂无达到阈值的设备':'正在采样，等待下一次更新']));
 heavy.forEach(function(r){
  items.push(E('div',{'class':'tk-heavy-row'},[E('span',{title:r.mac},[document.createTextNode((r.name||'未命名')+' · '+(r.ip||r.mac.slice(-5)))]),E('b',{},[fmtSize(r.down)+'/s']),E('b',{},[fmtSize(r.up)+'/s'])]));
 });
 box.replaceChildren.apply(box,items);
}
function toggleDevices(open){
 var box=document.getElementById('tk-heavy');if(!box)return;

 box.hidden=!open;if(!open){box.style.visibility=''}showDevices();

}
function derive(d) {
 var aliases=new Map();
 ((d.proxy&&d.proxy.bindings)||[]).forEach(function(b){if(b.name&&b.name!=='未命名')aliases.set(b.mac,b.name)});
 (d.client_list||[]).forEach(function(c){if(aliases.has(c.mac))c.name=aliases.get(c.mac)});
 var rates=measureDevices(d);
	var out = {
		temp: d.temp, mem: d.mem, memused: d.memused, memtotal: d.memtotal,
		uptime: d.uptime, load: d.load, clients: d.clients,
		client_list: d.client_list || [],
		stations:d.stations,insights:d.insights||{},connections:d.connections,lastSeen:d.last_seen||{},events:d.events, wan: d.wan, wifi: d.wifi || [], proxy: d.proxy, traffic: d.traffic || {},
		cpu: 0, down: rates.down, up: rates.up, sampled:samplesReady, rxtotal: d.rx, txtotal: d.tx
	};
	if (prev) {
		var di = d.cpu_idle - prev.idle, dtot = d.cpu_total - prev.total;
		if (dtot > 0) out.cpu = Math.max(0, Math.min(100, Math.round(100 - di * 100 / dtot)));
	}
	prev = { at: Date.now(), rx: d.rx, tx: d.tx, idle: d.cpu_idle, total: d.cpu_total };
	return out;
}

function makeRing(key, colour, icon, label) {
	var ring = svgEl('svg', { 'class': 'tk-ring', 'viewBox': '0 0 120 120', 'aria-hidden': 'true' }, [
		svgEl('circle', { 'class': 'tk-track', 'cx': '60', 'cy': '60', 'r': String(RING_R) }),
		svgEl('circle', {
			'class': 'tk-arc', 'id': 'tk-' + key + '-arc',
			'cx': '60', 'cy': '60', 'r': String(RING_R),
			'style': 'stroke:%s;stroke-dasharray:%.2f;stroke-dashoffset:%.2f'.format(colour, CIRC, CIRC)
		})
	]);
	var iconEl = svgEl('svg', { 'class': 'tk-gicon', 'viewBox': '0 0 24 24', 'style': 'fill:' + colour }, [
		svgEl('path', { 'd': icon })
	]);
	return E('div', { 'class':'tk-gauge' }, [
        E('div',{'class':'dial'},[ring,E('div',{'class':'tk-gval',id:'tk-'+key+'-val'},['—'])]),
        E('div',{'class':'tk-glabel'},[iconEl,label])
    ]);
}

function setRing(key, pct, text) {
	var arc = document.getElementById('tk-' + key + '-arc');
	if (arc) {
		pct = Math.max(0, Math.min(100, Number(pct) || 0));
		arc.style.strokeDashoffset = (CIRC * (1 - pct / 100)).toFixed(2);
	}
	var val = document.getElementById('tk-' + key + '-val');
	if (val) val.textContent = text;
 var tone=pct>=(key==='temp'?85:95)?'#ff758a':pct>=(key==='temp'?75:90)?'#ffc463':'';
 if(arc){if(!arc._normal)arc._normal=arc.style.stroke;arc.style.stroke=tone||arc._normal}
 if(val){if(val._normal===undefined)val._normal=val.style.color;val.style.color=tone||val._normal}
}

function setText(id, text) {
	var el = document.getElementById(id);
	if (el && el.textContent!==String(text)) el.textContent = text;
}

function pill(text, cls) {
	return E('span', { 'class': 'tk-pill' + (cls ? ' ' + cls : '') }, [text]);
}

// --- the cards -------------------------------------------------------------

// This badge reflects the router's own internet probe.
function netState(w) {
	if (!w || !w.up) return { text: '未连接', cls: 'warn' };
	if (w.online === '1') return { text: '已联网', cls: 'on' };
	if (w.online === '0') return { text: '无法访问外网', cls: 'warn' };
	return { text: '检测中', cls: 'off' };
}

var symbols = {
 system:'M4 4h16v12H4z M8 20h8 M12 16v4 M7 10h2l2-3 2 6 2-3h2',
 traffic:'M2 13h5l3-9 4 16 3-10 2 3h3',
 proxy:'M12 2l8 3v6c0 5-3 8-8 11-5-3-8-6-8-11V5z M8.5 12l2.5 2.5 4.5-5',
 lan:'M8 3h8v5H8z M12 8v5 M5 16v-3h14v3 M2 16h6v5H2z M16 16h6v5h-6z',
 clock:'M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0 M12 7v5l3 2',
 phone:'M8 2h8a2 2 0 0 1 2 2v16a2 2 0 0 1-2 2H8a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2 M11 18h2',
 device:'M3 4h18v13H3z M8 21h8 M12 17v4'
};
function icon(type) {
 return svgEl('svg', { 'class':'symbol', viewBox:'0 0 24 24','aria-hidden':'true' },[svgEl('path',{d:symbols[type]})]);
}
function title(type,label) {
 return E('h3',{},[icon(type),label]);
}
function identity(type,name) {
 return E('div',{'class':'ident'},[icon(type),E('span',{},[name || '未命名'])]);
}
var getMountPoints=rpc.declare({
 object:'luci',
 method:'getMountPoints',
 expect:{result:[]}
});
function refreshDisk(){
 if(document.hidden)return Promise.resolve();
 return getMountPoints().then(function(mounts){
  var disk=mounts.find(function(mount){return mount.mount==='/overlay'}) ||
   mounts.find(function(mount){return mount.mount==='/'});
  if(!disk || !Number.isFinite(disk.size) || !Number.isFinite(disk.free) || disk.size<=0){
   setText('tk-disk','—');
   return;
  }
  setText('tk-disk',fmtSize(Math.max(0,disk.size-disk.free))+' / '+fmtSize(disk.size));
 }).catch(function(){setText('tk-disk','—')});
}
function cardSystem(d) {
 return E('section',{'class':'tk-sec system'},[
  E('div',{'class':'tk-card'},[
   E('div',{'class':'tk-sec-head'},[
    title('system','系统信息'),
    E('div',{'class':'aux'},['连接数 ',E('b',{id:'tk-conns'},['—']),'　运行时间 ',E('b',{id:'tk-uptime'},[fmtDuration(d.uptime)])])
   ]),
   E('div',{'class':'tk-gauges'},[
    makeRing('cpu','#65dfd1',ICON_CPU,'CPU 使用率'),
    makeRing('temp','#ffc27b',ICON_TEMP,'CPU 温度'),
    makeRing('mem','#a89bff',ICON_MEM,'内存使用率')
   ]),
   E('div',{'class':'tk-system-facts'},[
    E('div',{id:'tk-wifi-summary','aria-label':'WiFi 状态'},[wifiSummary(d.wifi || [])]),
    E('span',{'class':'tk-storage-facts'},[
     E('span',{},['内存 ',E('b',{id:'tk-mem'},['—'])]),
     E('span',{},['磁盘 ',E('b',{id:'tk-disk'},['—'])])
    ])
   ])
  ])
 ]);
}
function flow(label,key,cls) {
 return E('div',{'class':'tk-flow '+(cls||'')},[
  E('div',{'class':'k'},[label]),E('div',{'class':'v',id:'tk-'+key},['—'])
 ]);
}
function jumpEvent(e){
 var p=currentProxy,b=(p.bindings||[]).find(function(b){return b.slot===e.slot && b.node_id===e.node});
 if(!b||!e.rev||e.rev!==p.rev||p.stale||p.applying){alert('配置已变化或状态待确认，无法安全定位');return}
 if(byNode){byNode='';document.getElementById('tk-node-filter').value='';filterNode()}
 if(issuesOnly) document.getElementById('tk-issues').click();
 var row=Array.from(document.querySelectorAll('#tk-proxy-rows tr')).find(function(r){return r.dataset.device===b.mac});
 if(row){row.scrollIntoView({block:'center'});row.animate([{background:'#425f74'},{background:'transparent'}],2000)}
}
async function allEvents(){
 var data;
 try{data=await fetch(L.url('admin','tk_status')+'?view=events',{cache:'no-store'}).then(function(r){return r.json()})}
 catch(e){alert('暂时无法读取运行事件');return}
 var dlg=document.createElement('dialog');
 dlg.style.cssText='position:fixed;inset:0;margin:auto;width:min(670px,92vw);max-height:78vh;overflow:auto;padding:20px;border:1px solid #40516a;border-radius:14px;background:#19212d;color:#d8e6fa';
 var list=E('div',{}),only=E('input',{type:'checkbox'});
 dlg.append(E('strong',{},['运行事件 · 最近 100 条　']),E('label',{},[only,' 只看异常　']),E('button',{type:'button',click:function(){dlg.close()}},['关闭']),list);
 if(currentProxy.can_restart)dlg.insertBefore(E('button',{type:'button',click:async function(){if(!confirm('清空运行事件记录？'))return;try{await tkAction('clear_events',{});dlg.close()}catch(err){alert(err.message)}}},['清空事件']),list);
 function render(){
  list.replaceChildren();
  (Array.isArray(data.events)?data.events:[]).forEach(function(e){
   if(only.checked && e.level!=='bad')return;
   var item=E('div',{style:'padding:10px 0;border-bottom:1px solid #324154;color:'+(e.level==='bad'?'#ffa1ab':e.level==='ok'?'#75eac5':'#aecfff')},[document.createTextNode(e.time+'　'+e.text+(e.count?' ×'+e.count:''))]);
   if(e.slot && e.rev && e.rev===currentProxy.rev)item.append(E('button',{type:'button',style:'float:right',click:function(){dlg.close();jumpEvent(e)}},['定位']));
   list.append(item);
  });
  if(!list.children.length)list.textContent='暂无记录';
 }
 only.onchange=render;dlg.onclose=function(){dlg.remove()};render();document.body.append(dlg);dlg.showModal();
}
function eventRows(d){
 var events=Array.isArray(d.events)?d.events.slice(0,5):[];
 if(!events.length)return [E('div',{'class':'tk-empty'},['暂无运行事件'])];
 return events.map(function(item){
  return E('div',{'class':'tk-event '+item.level,style:item.slot?'cursor:pointer':'',click:function(){if(item.slot)jumpEvent(item)}},[
   E('time',{},[item.time]),E('i',{}),E('span',{title:item.text},[document.createTextNode(item.text+(item.count?' ×'+item.count:''))])
  ]);
 });
}
function cardEvents(d){
 return E('section',{'class':'tk-sec tk-events'},[
  E('div',{'class':'tk-card'},[
   E('div',{'class':'tk-sec-head'},[title('clock','运行事件'),E('button',{type:'button','class':'aux',style:'background:none;border:none;cursor:pointer',click:allEvents},['查看全部 ›'])]),
   E('div',{id:'tk-event-list'},eventRows(d))
  ])
 ]);
}
function cardTraffic() {
 return E('section',{'class':'tk-sec traffic',tabindex:'0',
   mouseenter:function(){toggleDevices(true)},mousemove:function(e){
    if(e.clientY<document.getElementById('tk-trend').getBoundingClientRect().top)document.getElementById('tk-heavy').style.visibility='';
   },mouseleave:function(){toggleDevices(false);document.getElementById('tk-trend')._hover=null;setText('tk-trend-hint','实时趋势 · 60 秒')},
   keydown:function(e){if(e.key==='Escape')toggleDevices(false);if(e.key==='Enter')toggleDevices(document.getElementById('tk-heavy').hidden)},
   click:function(){if(matchMedia('(hover:none)').matches)toggleDevices(document.getElementById('tk-heavy').hidden)}
 },[
  E('div',{id:'tk-heavy',hidden:'hidden',mousemove:function(e){
    var canvas=document.getElementById('tk-trend'),r=canvas.getBoundingClientRect();
    if(e.clientY>=r.top&&e.clientY<=r.bottom&&e.clientX>=r.left&&e.clientX<=r.right&&this.scrollHeight<=this.clientHeight){
     canvas._hover=e.clientX-r.left;trendAt(canvas);
    }
   }}),
  E('div',{'class':'tk-card'},[
   E('div',{'class':'tk-sec-head'},[
    title('traffic','实时网络流量'), E('span',{'class':'aux',id:'tk-trend-hint'},['实时趋势 · 60 秒'])
   ]),
   E('div',{'class':'tk-flows'},[
    flow('下载','down','down'),flow('上传','up','up'),flow('外网累计下载','rx'),flow('外网累计上传','tx')
   ]),
   E('div',{'class':'plot'},[E('canvas',{id:'tk-trend',style:'cursor:crosshair',mousemove:function(e){
    var x=e.clientX-this.getBoundingClientRect().left;
    this._hover=x;trendAt(this);
   },mouseleave:function(){this._hover=null;setText('tk-trend-hint','实时趋势 · 60 秒');var box=document.getElementById('tk-heavy');if(box)box.style.visibility=''},role:'img','aria-label':'最近 60 秒下载和上传速率曲线'})])
  ])
 ]);
}
var samples=[];
var TREND_WINDOW_MS=60000;
var TREND_GAP_MS=6500;
function visibleTrendSamples(cutoff){
 var first=samples.findIndex(function(sample){return sample.time>=cutoff});
 var visible=samples.slice(first);
 if(first>0 && visible[0].time>cutoff){
  var before=samples[first-1], after=visible[0];
  var interval=after.time-before.time;
  if(interval<TREND_GAP_MS){
   var weight=(cutoff-before.time)/interval;
   visible.unshift({
    time:cutoff,
    down:before.down+(after.down-before.down)*weight,
    up:before.up+(after.up-before.up)*weight
   });
  }
 }
 return visible;
}
function trendAt(canvas){
 var a=canvas._axis,x=canvas._hover;
 if(!a||x==null||!a.points.length)return;
 var box=document.getElementById('tk-heavy');
 if(box)box.style.visibility='hidden';
 var time=a.latest-(a.right-x)*a.span/(a.right-a.left);
 if(x<a.left||x>a.right||time<a.points[0].time-250){setText('tk-trend-hint','暂无采样');return}
 var p=a.points.reduce(function(best,r){return Math.abs(r.time-time)<Math.abs(best.time-time)?r:best});
 setText('tk-trend-hint',new Date(p.time).toTimeString().slice(0,8)+'　↓ '+fmtSize(p.down)+'/s　↑ '+fmtSize(p.up)+'/s');
}
function drawTrend(){
 var canvas=document.getElementById('tk-trend');
 if (!canvas || !canvas.clientWidth) return;
 if(!samples.length){canvas._axis=null;canvas.getContext('2d').clearRect(0,0,canvas.width,canvas.height);setText('tk-trend-hint','等待采样');return}
 if(canvas._hover==null)setText('tk-trend-hint','实时趋势 · 60 秒');
 var width=canvas.clientWidth, height=canvas.clientHeight, ratio=Math.min(window.devicePixelRatio||1,2);
 if (height<40 || width<120) return;
 canvas.width=Math.round(width*ratio);
 canvas.height=Math.round(height*ratio);
 var ctx=canvas.getContext('2d');
 ctx.scale(ratio,ratio);
 var latest=samples[samples.length-1].time, floor=height-22, top=10, right=width-4;
 var span=Math.min(TREND_WINDOW_MS,Math.max(12000,Math.ceil((latest-samples[0].time)/12000)*12000));
 var visible=visibleTrendSamples(latest-span);
 var peak=1024;
 visible.forEach(function(s){peak=Math.max(peak,s.down,s.up)});
 var unit=peak>=1048576?1048576:1024;
 var step=Math.pow(10,Math.floor(Math.log10(peak/unit)));
 var max=Math.ceil(peak/unit/step*2)*step*unit/2;
 ctx.font='11px "Segoe UI",sans-serif';
 ctx.fillStyle='#98aabe';
 ctx.textBaseline='middle';
 var left=Math.ceil(ctx.measureText(fmtSize(max)+'/s').width)+10;
 canvas._axis={latest:latest,span:span,left:left,right:right,points:visible};trendAt(canvas);
 for(var i=0;i<=2;i++){
  var y=top+(floor-top)*i/2;
  ctx.strokeStyle='#344255';
  ctx.setLineDash([3,4]);
  ctx.beginPath();ctx.moveTo(left,y);ctx.lineTo(right,y);ctx.stroke();
  ctx.fillText(i===2?'0':fmtSize(max*(1-i/2))+'/s',0,y);
 }
 ctx.setLineDash([]);
 [4,3,2,1,0].forEach(function(tick,i){
  var label=tick?(span*tick/4000)+' 秒'+(i===0?'前':''):'现在';
  if(width<380 && i%2) return;
  ctx.textAlign=i===0?'left':i===4?'right':'center';
  ctx.fillText(label,left+(right-left)*i/4,height-6);
 });
 function trace(key,color){
  var points=visible.map(function(s){
   return {x:right-(latest-s.time)/span*(right-left), y:floor-s[key]/max*(floor-top), time:s.time};
  });
  var fill=ctx.createLinearGradient(0,top,0,floor);
  fill.addColorStop(0,color+'48');fill.addColorStop(1,color+'04');
  var start=0;
  for(var end=0;end<points.length;end++){
   if(end+1<points.length && points[end+1].time-points[end].time<TREND_GAP_MS) continue;
   ctx.beginPath();ctx.moveTo(points[start].x,points[start].y);
   for(var j=start+1;j<=end;j++){
    var a=points[j-1],b=points[j],mid=(a.x+b.x)/2;
    ctx.bezierCurveTo(mid,a.y,mid,b.y,b.x,b.y);
   }
   ctx.strokeStyle=color;ctx.lineWidth=2;ctx.stroke();
   ctx.lineTo(points[end].x,floor);ctx.lineTo(points[start].x,floor);
   ctx.closePath();ctx.fillStyle=fill;ctx.fill();
   start=end+1;
  }
  var last=points[points.length-1];
  ctx.beginPath();ctx.arc(last.x,last.y,3,0,Math.PI*2);ctx.fillStyle=color;ctx.fill();
 }
 trace('down','#5be1cc');trace('up','#88aaff');
}
var issuesOnly=false, currentProxy={};
function filterIssues(ev){
 var button=ev.currentTarget;
 issuesOnly=!issuesOnly;
 button.setAttribute('aria-pressed',String(issuesOnly));
 var rows=document.getElementById('tk-proxy-rows');
 rows._key=null;rows.replaceChildren.apply(rows,proxyRows(currentProxy));
}


// 状态 tells the operator whether the phone's proxy is actually carrying
// traffic, not merely that a binding exists: a bound device can still be
// offline because its node is unreachable, and that is the case worth seeing.
function proxyReady(b) {
	return b.ok && b.deployed && b.up && b.health === true;
}

var restarting = Object.create(null), focusMac = '';
function isFault(b) {
 return !proxyReady(b) && !(b.deployed && b.up && b.health == null);
}
function restartButton(b,p) {
 if (!p.can_restart || !b.ok) return '';
 var active = restarting[b.mac] > Date.now();
 var attrs = {type:'button','class':'tk-chip',style:'margin-left:8px;cursor:pointer',title:'只重启此设备的代理',
 click:function(){
  if (restarting[b.mac]>Date.now() || !window.confirm('仅重启 '+b.name+'（'+b.mac+'）的代理？')) return;
  restarting[b.mac]=Date.now()+8000;
  fetch(L.url('admin','tk_restart_one'),{method:'POST',credentials:'same-origin',
   body:new URLSearchParams({token:L.env.token || '',mac:b.mac})})
   .then(function(r){return r.json();}).then(function(r){
    if (!r.queued) throw new Error(r.error || '未提交');
    return pollStatus();
   }).catch(function(err){delete restarting[b.mac];window.alert(err.message);});
 }};
 if (active || p.applying) attrs.disabled='disabled';
 return E('button',attrs,[active?'已请求':'重启代理']);
}
var byNode='';
async function tkAction(view,params){
 var r=await fetch(L.url('admin','tk_status')+'?view='+view,{method:'POST',body:new URLSearchParams(Object.assign({token:L.env.token||''},params))}).then(function(r){return r.json()});
 if(!r.ok)throw Error(r.error||'操作未完成');
 return r;
}
function diagnosis(b,p){
 var dlg=document.createElement('dialog');
 dlg.style.cssText='position:fixed;inset:0;margin:auto;width:min(450px,92vw);padding:20px;background:#192330;color:#e3efff;border:1px solid #41516c;border-radius:14px';
 function line(label,value){var x=document.createElement('div');x.style.cssText='padding:9px 0;border-bottom:1px solid #35445a;overflow-wrap:anywhere';x.textContent=label+'　'+value;dlg.append(x)}
 line('设备',b.name+' · '+b.mac);
 line('节点',b.node||'未指定');
 line('防直连',b.guard==='ok'?'已保护':b.guard_message||'待确认');
 if(b.blocks!=null)line('防直连匹配',b.blocks+' 包（本轮统计）');
 if(b.detail&&b.health===false&&b.detail.cause)line('故障线索',b.detail.cause);
 if(b.detail&&b.detail.recovered)line('上次恢复',new Date(b.detail.recovered*1000).toLocaleString()+' · 耗时 '+b.detail.elapsed+' 秒');
 if(b.incidents>=3)line('节点波动','30 分钟内出现 '+b.incidents+' 次独立异常');
 line('代理进程与转发',b.up&&b.deployed?'已就绪':'未就绪');
 line('联网检测',b.reason||'等待检测');
 if(b.exit_ip)line('出口核对',b.same_exit===true?'与本地公网 IP 相同，请核对线路':b.same_exit===false?'与本地公网 IP 不同':'暂未确认');
 if(b.health!==true&&/中转|落地|DNS/.test(b.reason||''))line('排查建议',b.reason.includes('DNS')?'检查独立 DNS 是否可用':b.reason.includes('中转')?'检查前置中转连接和端口':'核对落地端口、账号及密码，详见运行事件');
 line('DNS',b.health===true?'已通过':(b.reason||'').includes('DNS')?'检测异常':'未确认');
 line('最近通过',b.last_ok?new Date(b.last_ok*1000).toLocaleString():'暂无记录');
 if(b.fault_seconds!=null)line('故障持续',Math.floor(b.fault_seconds/60)+'分'+b.fault_seconds%60+'秒');
 var msg=E('p',{});dlg.append(msg);
 if(p.can_restart){
  dlg.append(E('button',{type:'button',click:async function(e){e.currentTarget.disabled=true;try{await tkAction('retest',{mac:b.mac});dlg.close();pollStatus()}catch(err){msg.textContent=err.message}}},['重新检测']));
  if(b.ok)dlg.append(restartButton(b,p));
  if(b.node_id)dlg.append(E('button',{type:'button',click:async function(){
   var value=prompt('节点到期日期（YYYY-MM-DD），留空取消提醒',b.expiry||'');
   if(value===null)return;
   try{await tkAction('expiry',{id:b.node_id,date:value});dlg.close();pollStatus()}catch(err){msg.textContent=err.message}
  }},['到期提醒']));
 }
 dlg.append(E('button',{type:'button',click:function(){dlg.close()}},['关闭']));
 dlg.onclose=function(){dlg.remove()};document.body.append(dlg);dlg.showModal();
}
function attachClients(d){
 if(!d.proxy)return;
 var clients=new Map((d.client_list||[]).map(function(c){return [c.mac,c]}));
 (d.proxy.bindings||[]).forEach(function(b){
  var c=clients.get(b.mac);
  b.ip=c && c.ip;
  var m=b.mac.toLowerCase(),meta=d.insights||{},st=(d.stations||{})[m];
  b.blocks=(meta.blocks||{})[m];
  b.incidents=(meta.unstable||{})[b.node_id]||0;
  b.detail=(meta.detail||{})[b.slot];
  if(b.detail&&b.detail.node!==b.node_id)b.detail=null;
  b.idle=(meta.idle||{})[m];
  b.duration=st&&st.age!=null?'已连接 '+fmtDuration(st.age):((meta.online||{})[m]!=null?'连续可见 '+fmtDuration(meta.online[m]):'');
  b.lastSeen=(d.lastSeen||{})[b.mac.toLowerCase()];
  b.presence=b.duration|| (c && c.link==='wifi'?'WiFi 在线':c && c.link==='arp'?'最近可见':b.lastSeen?'上次可见 '+new Date(b.lastSeen*1000).toLocaleString():c?'仅有租约':'未发现 / 可能离线');
  if(b.idle&&!b.duration)b.presence='⚠ 已 '+b.idle+' 天未见';
 });
}
function filterNode(){
 var rows=document.getElementById('tk-proxy-rows');
 if(rows){rows._key=null;rows.replaceChildren.apply(rows,proxyRows(currentProxy))}
}
function syncNodes(p){
 var select=document.getElementById('tk-node-filter');
 if(!select||p.stale)return;
 var opts=new Map();
 (p.bindings||[]).forEach(function(b){if(b.node_id)opts.set(b.node_id,[b.node,b.address,b.port].filter(Boolean).join(' · '))});
 var key=JSON.stringify(Array.from(opts));
 if(select._key===key)return;
 select._key=key;
 select.replaceChildren(new Option('全部节点',''));
 opts.forEach(function(label,id){select.add(new Option(label,id))});
 if(!opts.has(byNode))byNode='';
 select.value=byNode;
}
function copyMac(b){
 var copy=navigator.clipboard;
 if(copy)copy.writeText(b.mac).catch(function(){prompt('复制 MAC 地址',b.mac)});
 else {var x=document.createElement('textarea');x.value=b.mac;document.body.append(x);x.select();var ok=document.execCommand('copy');x.remove();if(!ok)prompt('复制 MAC 地址',b.mac)}
}
var rowCache=new Map();
async function changeRemark(b){
 var name=prompt('修改绑定备注（同一行的两个 MAC 共用）',b.remark||'');
 if(name==null||name.trim()===(b.remark||''))return;
 try{
  await tkAction('remark',{id:b.row_id,mac:b.mac,old:b.remark||'',name:name.trim()});
  await pollStatus();
 }catch(e){alert(e.message)}
}
function deviceName(b,p){
 var el=identity('phone',b.name);
 if(p.can_restart&&!p.stale&&b.row_id){
  el.style.cursor='pointer';el.tabIndex=0;el.title='点击修改绑定备注';el.setAttribute('role','button');
  el.onclick=function(){changeRemark(b)};
  el.onkeydown=function(e){if(e.key==='Enter'||e.key===' '){e.preventDefault();el.click()}};
 }
 return el;
}
function proxyRows(p) {
	var faults=[], checking=[], normal=[];
 (p.bindings || []).forEach(function(b){
  if(!p.stale && byNode && b.node_id!==byNode)return;
  if(p.stale) normal.push(b);
  else if(isFault(b)) faults.push(b);
  else if(!proxyReady(b)) checking.push(b);
  else if(!issuesOnly) normal.push(b);
 });
 var nextCache=new Map();
 var rows = faults.concat(checking,normal).map(function(b) {
        var key=JSON.stringify([b.row_id,b.remark,b.same_exit,p.guard&&p.guard.booting,b.detail,b.blocks,b.incidents,b.expiry,b.last_ok,b.guard,b.mac,b.slot,b.node_id,b.exit_ip,b.exit_status,b.exit_at,b.name,b.node,b.ip,b.presence,b.reason,b.guard_message,b.ok,b.health,b.deployed,b.up,b.fault_seconds,p.stale,p.applying,p.can_restart,restarting[b.mac]>Date.now(),b.mac===focusMac]);
        var cached=rowCache.get(key);
        if(cached){nextCache.set(key,cached);return cached}
        var rendered=E('tr', {'data-device':b.mac,style:!p.stale && isFault(b) && b.mac===focusMac?'outline:2px solid #ffb454;outline-offset:-2px':''}, [
			E('td', {}, [deviceName(b,p),!p.stale&&(isFault(b)||b.guard_message||b.same_exit)?E('a',{style:'font-size:12px;color:#78d9ee',href:L.url('admin','phone','pages','bindings')+'#tk-guard-'+b.mac.replace(/:/g,'')},['定位绑定 →']):'']),
			E('td', {}, [E('span',{title:'点击复制 MAC',style:'cursor:pointer',click:function(){copyMac(b)}},[b.mac]),E('small',{style:'display:block;color:#99b2cc'},[p.stale?'状态未知':(b.ip||'')+' '+b.presence])]),
            E('td', {}, [b.node_id?E('a',{href:L.url('admin','services','passwall','node_config',b.node_id),title:'编辑节点'},[document.createTextNode(b.node||'—')]):'—',
             b.incidents>=3?E('small',{style:'display:block;color:#ffb564'},['波动 · 30分钟 '+b.incidents+' 次']):'',
             b.expiry?E('small',{style:'display:block;color:'+(Date.parse(b.expiry+'T00:00:00')-Date.now()<=7*86400000?'#ffb564':'#a0b6ce')},[b.expiry+' 到期']):'']),
            E('td', {'class':'tk-exit',title:b.exit_at?'最近查询 '+new Date(b.exit_at*1000).toLocaleTimeString():'通过对应代理查询'},[p.stale?'—':b.exit_ip||b.exit_status||'—',!p.stale&&b.same_exit?E('small',{style:'display:block;color:#ffb564',title:'可能共用公网出口，请核对线路'},['与本地出口相同']):'']),
			E('td', { title:'点击状态查看诊断 · '+(b.reason||'')+(b.last_ok?' · 上次通过 '+new Date(b.last_ok*1000).toLocaleTimeString():''),style:'cursor:pointer',click:function(e){if(!p.stale&&!e.target.closest('button'))diagnosis(b,p)} }, p.stale?[pill('状态未知','tk-unknown')]:[proxyReady(b) ? pill('正常') : pill(b.deployed && b.up && b.health == null ? (b.reason === '连续两次检测失败，正在复核' ? '复核中' : '检测中') : ((b.guard==='ok'?'代理异常 · 已保护':'代理异常')+(typeof b.fault_seconds==='number' ? ' · '+(b.fault_seconds<60 ? b.fault_seconds+'秒' : Math.floor(b.fault_seconds/60)+'分'+b.fault_seconds%60+'秒') : '')), isFault(b)?'warn':'tk-unknown'),restartButton(b,p),
            isFault(b)&&b.reason?E('small',{style:'display:block;color:#ffabb4'},[document.createTextNode(b.reason)]):'',
            b.guard_message ? E('small',{style:'display:block;color:#ffc46b'},[b.guard_message]) : ''])
        ]);
        nextCache.set(key,rendered);
        return rendered;
    });
    rowCache=nextCache;
    if (!rows.length)
		rows.push(E('tr', {}, [
			E('td', { 'colspan': '5' }, [
				E('span', { 'class': 'tk-empty' }, [issuesOnly?'当前没有异常设备':'尚无设备绑定，可在“手机节点绑定 → 设备绑定”中添加'])
			])
		]));
	return rows;
}

// 代理状态 leads with its three facts as badges next to the title, so the
// operator sees whether the proxy is up without reading across the card.
var guardTimer, guardExpanded = false;
function armGuardExpiry(badge,stale){
	clearTimeout(guardTimer);
	if (!stale) guardTimer = setTimeout(function(){
		if (!badge.isConnected) return;
		var panel = document.getElementById('tk-guard-details');
		if (panel) {panel.hidden=true;panel._key=null}
        var chips=badge.parentElement;
        if(chips)chips._key=null;
		badge.replaceWith(guardChip({guard:{error:'stale'}}));
	},12000);
}
function guardChip(p) {
	var g = p.guard || {};
	var waiting = g.pending || 0, failed = g.failed || 0;
	var count = (p.bindings || []).length;
	var stale = g.error === 'stale' || (!p.guard && !p.guarded);
	var error = !!g.error || failed > 0 || (!p.guard && !p.guarded && count > 0);
	var state = stale ? 'pending' : error ? 'fault' : waiting ? 'pending' : count ? 'safe' : 'idle';
	var label = stale ? (g.booting?'启动校验中':'状态待确认') : error ? '保护异常' + (failed ? ' · '+failed+' 台' : '') :
		waiting ? '正在校验 · '+waiting+' 台' : count ? '全部已保护' : '无绑定';
	if (error && waiting) label += ' · 校验中 '+waiting+' 台';
	var clickable = !stale && (error || waiting);
	if (!clickable) guardExpanded = false;
	var attrs = {'class':'tk-chip tk-chip-guard tk-g-'+state};
	if (clickable) {
		attrs.type = 'button';
		attrs['aria-expanded'] = String(guardExpanded);
		attrs['aria-controls'] = 'tk-guard-details';
		attrs.click = function(e) {
			guardExpanded = !guardExpanded;
			e.currentTarget.setAttribute('aria-expanded',String(guardExpanded));
			document.getElementById('tk-guard-details').hidden = !guardExpanded;
		};
	}
	var badge = E(clickable ? 'button':'span',attrs,[
		E('span',{},['防直连']), E('b',{},['· '+label]),clickable ? '⌄' : ''
	]);
	armGuardExpiry(badge,stale);
	return badge;
}
function guardDetails(p) {
	var g = p.guard || {}, lines = [];
	if (g.message || !p.guard) lines.push(E('span',{},[g.message || '暂时无法读取巡检结果']));
	(Array.isArray(g.details) ? g.details : []).forEach(function(item) {
		var id = String(item.mac || '').replace(/:/g,'');
		if (!/^[a-f0-9]{12}$/i.test(id)) return;
		var text = (item.name || '未命名')+' · '+item.mac+'　'+(item.message || '状态待确认');
		var attrs = {'class':item.reason==='waiting'?'tk-g-wait':'tk-g-alert'};
		if (item.reason !== 'retained') {
			attrs.href = L.url('admin','phone','pages','bindings')+'#tk-guard-'+id;
			text += '　定位 →';
		}
		lines.push(E(attrs.href?'a':'span',attrs,[document.createTextNode(text)]));
	});
	var panel = E('div',{id:'tk-guard-details'},lines);
	panel.hidden = !guardExpanded;
	return panel;
}

function proxyChips(p) {
	var rows = p.bindings || [];
	var bindings = rows.length;
	if(p.stale) return [E('span',{'class':'tk-chip tk-chip-running tk-unknown'},['状态未知']),guardChip({guard:{error:'stale'}})];
 var running = rows.some(proxyReady);
	var chips = [
		E('span', { 'class': 'tk-chip tk-chip-running' + (running ? '' : ' warn') }, [
			E('span', { 'class': 'dot' }),
			running ? '代理运行中' : (bindings ? (rows.some(function(b){return b.deployed && b.up && b.health == null;}) ? '检测中' : '异常') : '无绑定')
		]),
		E('span', { 'class': 'tk-chip tk-chip-relay' + (p.enabled ? '' : ' warn') }, [
			E('span', {}, ['统一中转']),
			E('b', {}, [p.enabled ? '· ' + (p.relay_node || '未指定') : '· 未开启'])
		]),
		E('span', { 'class': 'tk-chip tk-chip-bound' }, [
			E('span', {}, ['已绑定']),
			E('b', {}, ['· ' + bindings + ' 台'])
		]),
		guardChip(p)
	];
    chips.push(E('span',{'class':'tk-chip',style:'color:#b5c8ee;background:#223044;border-color:#394861'},['自动切换 '+(p.auto_switch?'已开':'已关')+' · 备选 '+(p.candidates||0)+(p.switched?' · 最近 '+p.switched:'')]));
    if(p.guard&&p.guard.drops!=null)chips.push(E('span',{'class':'tk-chip',title:'当前规则的丢弃包数，重载后可能清零'},['拦截 '+p.guard.drops+' 包']));
    var faults=rows.filter(isFault);
    if (faults.length) chips.push(E('button',{type:'button','class':'tk-chip warn',style:'cursor:pointer',click:function(){
        if(byNode){byNode='';document.getElementById('tk-node-filter').value='';filterNode()}
        var index=faults.findIndex(function(b){return b.mac===focusMac;});
        focusMac=faults[(index+1)%faults.length].mac;
        document.querySelectorAll('#tk-proxy-rows tr[data-device]').forEach(function(row){
          var hit=row.getAttribute('data-device')===focusMac;
          row.style.outline=hit?'2px solid #ffb454':'';rowCache.clear();
          if(hit) row.scrollIntoView({block:'center',behavior:'smooth'});
        });
    }},['异常 · '+faults.length+' 台 ↧']));
    if(p.applying) chips.push(E('span',{'class':'tk-chip'},['正在恢复代理 '+rows.filter(function(b){return b.deployed && b.up;}).length+'/'+bindings]));
    if (p.dhcp_pending)
		chips.push(E('span', { 'class': 'tk-chip warn' }, ['DHCP 设置未生效，等待重试']));
	return chips;
}

function cardProxy(d) {
	var p = d.proxy || {};
	return E('div', { 'class': 'tk-sec tk-proxy' }, [
		E('div', { 'class': 'tk-card' }, [
			E('div', { 'class': 'tk-sec-head tk-head-inline' }, [
				title('proxy','代理状态'),
                E('select',{id:'tk-node-filter',style:'width:140px;max-width:100%',change:function(e){byNode=e.target.value;filterNode()}},[E('option',{value:''},['全部节点'])]),
				E('div', { 'class': 'tk-chips', 'id': 'tk-proxy-chips' }, proxyChips(p)),
                E('button',{id:'tk-issues',type:'button','aria-pressed':'false',click:filterIssues},['只看异常'])
			]),
			guardDetails(p),E('div',{'class':'table-area'},[E('table', { 'class': 'tk-tbl' }, [
				E('thead', {}, [E('tr', {}, [
					E('th', {}, ['设备']), E('th', {}, ['MAC 地址']),
					E('th', {}, ['代理节点']), E('th', {}, ['出口 IP']), E('th', {}, ['状态'])
				])]),
				E('tbody', { 'id': 'tk-proxy-rows' }, proxyRows(p))
                ])
			])
		])
	]);
}

function wifiSummary(list) {
	if (!list.length)
		return E('span', { 'class': 'tk-empty' }, ['未检测到无线接口']);
	return E('ul', { 'class': 'tk-wifi-networks' }, list.map(function(w) {
		var band = String(w.band || '').replace(/^(\d+(?:\.\d+)?)G$/, '$1 GHz');
		return E('li', { 'class': 'tk-wifi-network' }, [
			E('strong', { 'class': 'tk-wifi-ssid' }, ['WIFI:' + (w.ssid || '—')]),
			band ? E('span', { 'class': 'tk-wifi-band' }, [band]) : '',
			w.channel ? E('span', { 'class': 'tk-wifi-channel' }, ['信道 ' + w.channel]) : '',
			E('span', { 'class': 'tk-wifi-clients' }, ['在线 ' + (w.clients || 0) + ' 台'])
		]);
	}));
}

function deviceRows(d) {
	var clients = d.client_list || [];
	var t = d.traffic || {};
	if (!clients.length)
		return E('div', { 'class': 'tk-empty' }, ['暂未发现设备']);
	return E('table', { 'class': 'tk-tbl' }, [
		E('thead', {}, [E('tr', {}, [
			E('th', {}, ['名称']), E('th', {}, ['MAC 地址']), E('th', {}, ['IP 地址']),
			E('th', { 'class': 'tk-num' }, ['累计下载']), E('th', { 'class': 'tk-num' }, ['累计上传']),
			E('th', {}, ['状态'])
		])]),
		E('tbody', { 'id': 'tk-device-rows' }, clients.map(function(c) {
			var m = t[(c.mac || '').toLowerCase()] || {};
			return E('tr', {}, [
				E('td', {}, [identity('device',c.name)]),
				E('td', {}, [c.mac]),
				E('td', {}, [c.ip || '—']),
				E('td', { 'class': 'tk-num' }, [m.rx ? fmtSize(m.rx) : '—']),
				E('td', { 'class': 'tk-num' }, [m.tx ? fmtSize(m.tx) : '—']),
				E('td', {}, [pill('在线')])
			]);
		}))
	]);
}

function cardDevices(d) {
	var n = (d.client_list || []).length;
	return E('div', { 'class': 'tk-sec local-devices' }, [
		E('div', { 'class': 'tk-card' }, [
			E('div', { 'class': 'tk-sec-head tk-head-inline' }, [
				title('lan','局域网设备'),
				E('div', { 'class': 'tk-chips' }, [
					E('span', { 'class': 'tk-chip' }, [
						E('b', { 'id': 'tk-clients' }, ['共 %d 台'.format(n)])
					])
				])
			]),
			E('div', { 'id': 'tk-device-box', 'class':'table-area' }, [deviceRows(d)])
		])
	]);
}

function apply(d) {
	if (!d || typeof d.temp === 'undefined') return;
    attachClients(d);currentProxy=d.proxy||{};syncNodes(currentProxy);
    var now=Date.now();
    if(samples.length && (now-samples[samples.length-1].time>6000 || now<samples[samples.length-1].time))samples=[];
    if(d.sampled)samples.push({time:now,down:d.down||0,up:d.up||0});
    while(samples.length>1 && samples[1].time<=now-TREND_WINDOW_MS) samples.shift();
    drawTrend();
    setText('tk-stamp','更新于 '+new Date(now).toTimeString().slice(0,8));
    document.getElementById('tk-stale').hidden=true;
	setRing('cpu', d.cpu, '%d%%'.format(d.cpu));
	setRing('temp', d.temp, '%d°C'.format(d.temp));
	setRing('mem', d.mem, '%d%%'.format(d.mem));
	showDevices();setText('tk-conns',String(d.connections==null?'—':d.connections));
 setText('tk-down', d.sampled?fmtSize(d.down) + '/s':'—');
	setText('tk-up', d.sampled?fmtSize(d.up) + '/s':'—');
	setText('tk-rx', Number.isFinite(d.rxtotal)?fmtSize(d.rxtotal):'—');
	setText('tk-tx', Number.isFinite(d.txtotal)?fmtSize(d.txtotal):'—');
	setText('tk-mem', '%d MB / %d MB'.format(d.memused, d.memtotal));
	setText('tk-uptime', fmtDuration(d.uptime || 0));
	setText('tk-clients', '共 %d 台'.format(d.clients));
	var net = document.getElementById('tk-net');
	if (net) {
		var s = netState(d.wan);
		net.textContent = s.text;
		net.className = 'tk-chip tk-system-net ' + s.cls;
	}
}

// Lists change membership, so they are rebuilt rather than patched in place.
function updateRows(body,data){
 var list=proxyRows(data);
 
 // Keep current rows attached. Only insert or move changed devices.
 for(var i=0;i<list.length;i++){
  if(body.children[i]===list[i])continue;
  var fragment=document.createDocumentFragment();
  var end=Math.min(list.length,i+25);
  var start=i;
  while(i<end && list[i].parentNode!==body){fragment.appendChild(list[i]);i++}
  if(i===start){body.insertBefore(list[i],body.children[start]||null)}
  else {body.insertBefore(fragment,body.children[start]||null);i--}
 }
 while(body.children.length>list.length)body.lastElementChild.remove();
}
function refreshLists(d) {
	var log=document.getElementById('tk-event-list'),key=JSON.stringify(d.events||[]);
 if(log && log._key!==key){log.replaceChildren.apply(log,eventRows(d));log._key=key}
 var wifi = document.getElementById('tk-wifi-summary');
	if(wifi && wifi._key!==JSON.stringify(d.wifi)){wifi._key=JSON.stringify(d.wifi);wifi.replaceChildren(wifiSummary(d.wifi||[]))}
	var box = document.getElementById('tk-device-box');
	var clientKey=JSON.stringify([d.client_list,d.traffic]);
 if(box && box._key!==clientKey){box._key=clientKey;box.replaceChildren(deviceRows(d))}
	var rows = document.getElementById('tk-proxy-rows');
	var rk=JSON.stringify([d.proxy,issuesOnly,byNode,focusMac,Object.keys(restarting).filter(function(k){return restarting[k]>Date.now()})]);
 if(rows && rows._key!==rk){rows._key=rk;updateRows(rows,d.proxy||{})}
	var detail = document.getElementById('tk-guard-details');
	var chips = document.getElementById('tk-proxy-chips');
	var ck=JSON.stringify([d.proxy,issuesOnly,byNode]);
    if (chips && chips._key!==ck) { chips._key=ck;while (chips.firstChild) chips.removeChild(chips.firstChild); proxyChips(d.proxy || {}).forEach(function(c) { chips.appendChild(c); }); }
    else if(chips && d.proxy && !d.proxy.stale && d.proxy.guard && d.proxy.guard.error!=='stale'){
      // A fresh response with identical values keeps the current badge valid.
      var badge=chips.querySelector('.tk-chip-guard');
      if(badge)armGuardExpiry(badge,false);
    }
	var dk=JSON.stringify([d.proxy&&d.proxy.guard,guardExpanded]);
    if(detail&&detail._key!==dk){var next=guardDetails(d.proxy||{});next._key=dk;detail.replaceWith(next)}
}

function loadWithRate() {
	return fetchStatus().then(function(first) {
		if (!first || first.error) return first;
        prev=null; derive(first);
		return new Promise(function(resolve) {
			setTimeout(function() {
				fetchStatus().then(function(second) {
					if (second && !second.error) { resolve(derive(second)); }
					else resolve(second || {});
				});
			}, 500);
		});
	});
}

var pendingStatus;
function pollStatus() {
 if(document.hidden)return Promise.resolve();
 if(pendingStatus)return pendingStatus;
 pendingStatus=updateStatus().finally(function(){pendingStatus=null});
 return pendingStatus;
}
function updateStatus() {
	return fetchStatus().then(function(next) {
		if(document.hidden)return;
        if (next && !next.error) {
			var d = derive(next);
			apply(d);
			refreshLists(d);
        } else {
            var warn=document.getElementById('tk-stale');
            if(warn) warn.hidden=false;heavy=[];samplesReady=false;trafficSamples.clear();heldRates.clear();showDevices();
            samples=[];drawTrend();setText('tk-down','—');setText('tk-up','—');
            if(!currentProxy.stale){
              currentProxy={stale:true,bindings:currentProxy.bindings||[]};
              var rows=document.getElementById('tk-proxy-rows');
              if(rows){rows._key=null;rows.replaceChildren.apply(rows,proxyRows(currentProxy))}
              var chips=document.getElementById('tk-proxy-chips');
              if(chips){chips._key=null;chips.replaceChildren.apply(chips,proxyChips(currentProxy))}
              var detail=document.getElementById('tk-guard-details');
              if(detail) detail.hidden=true;
              var net=document.getElementById('tk-net');
              if(net){net.className='tk-chip tk-system-net tk-unknown';net.textContent='状态未知'}
            }
		}
	});
}

function build(data) {
	ensureStyle();
	var d = data || {};
	var net=netState(d.wan);
    samples=[];issuesOnly=false;attachClients(d);currentProxy=d.proxy||{};syncNodes(currentProxy);
    if(d.error){d.proxy=currentProxy={stale:true};net={text:"状态未知",cls:"tk-unknown"}}
    var v = E('div', { 'class': 'tk-wrap',id:'tk-dash' }, [
        E('div', { 'class': 'tk-topbar' }, [
            E('h2', {}, ['概览']),
            E('span',{'class':'tk-chip tk-system-net '+net.cls,id:'tk-net'},[net.text]),
            E('div',{'class':'stamp'},[icon('clock'),E('span',{id:'tk-stamp'},['等待更新'])])
        ]),
        E('div',{id:'tk-stale','class':'tk-err',role:'status'},['状态更新暂停，正在重试']),
        cardSystem(d),cardTraffic(),cardEvents(d),cardProxy(d),cardDevices(d)
    ]);
    v.querySelector('#tk-stale').hidden=!d.error;
    requestAnimationFrame(function(){if(v.isConnected){apply(d);refreshDisk()}});
    document.addEventListener('visibilitychange',function resume(){
      if(!v.isConnected){document.removeEventListener('visibilitychange',resume);return}
      if(document.hidden){v._away=Date.now();return}
      if(v._away&&Date.now()-v._away>6000){
       samples=[];trafficSamples.clear();heldRates.clear();heavy=[];samplesReady=false;showDevices();drawTrend();
      }
      if(pendingStatus)pendingStatus.finally(pollStatus);else pollStatus();
    });
    poll.add(pollStatus, POLL_INTERVAL);
    poll.add(refreshDisk, 30);
    
return v;
}

return view.extend({
	load: function() {
		return loadWithRate();
	},

	render: function(data) {
		try {
			return build(data);
		}
		catch (e) {
			return E('div', { 'class': 'tk-wrap' }, [
				E('div', { 'class': 'tk-card' }, [
					E('h3', {}, ['TK 概览 v6 — 渲染失败']),
					E('div', { 'class': 'tk-err' }, [
						String(e && e.message ? e.message : e), '\n',
						String(e && e.stack ? e.stack : '')
					])
				])
			]);
		}
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
