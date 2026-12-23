// Password changing for both accounts. Written as a JS view for the same reason
// the overview is: this LuCI is a single-page app, and a template's scripts would
// never run. Who you are comes from the endpoint, so the operator section only
// appears for root.
'use strict';
'require view';
'require ui';

var STYLE = '.tk-wrap{max-width:720px}.tk-card{background:rgba(255,255,255,.035);border:1px solid rgba(255,255,255,.10);border-radius:14px;padding:18px 22px;margin:0 0 20px}' +
	'.tk-card h3{margin:0 0 6px;font-size:16px;font-weight:600}.tk-hint{opacity:.65;font-size:13px;margin:0 0 16px}' +
	'.tk-row{display:flex;align-items:center;gap:14px;padding:7px 0}.tk-row label{width:96px;opacity:.75;font-size:13px}' +
	'.tk-row input{flex:1;min-width:0;padding:7px 11px;border-radius:9px;border:1px solid rgba(255,255,255,.18);background:rgba(255,255,255,.05);color:inherit;font-size:13px}' +
	'.tk-actions{margin-top:14px;padding-left:110px}.tk-msg{min-height:18px;font-size:13px;margin-top:10px;padding-left:110px}' +
	'.tk-msg.ok{color:#6ee7a0}.tk-msg.bad{color:#ff8a80}';

function ensureStyle() {
	if (document.getElementById('tk-pw-style')) return;
	var s = document.createElement('style');
	s.id = 'tk-pw-style';
	s.appendChild(document.createTextNode(STYLE));
	document.head.appendChild(s);
}

function field(id, label) {
	return E('div', { 'class': 'tk-row' }, [
		E('label', { 'for': id }, [label]),
		E('input', { 'id': id, 'type': 'password', 'autocomplete': 'new-password' })
	]);
}

// One submit path for both forms. `fields` maps the parameter names the endpoint
// expects onto the input ids of this card - reading them by any other key is how
// an earlier revision ended up posting an empty password for every attempt.
function submit(action, fields, msgEl) {
	var value = function (key) {
		var el = fields[key] ? document.getElementById(fields[key]) : null;
		return el ? el.value : '';
	};
	var m = document.getElementById(msgEl);
	m.className = 'tk-msg';
	m.textContent = '';

	if (value('new') !== value('confirm')) {
		m.className = 'tk-msg bad';
		m.textContent = '两次输入的新密码不一致';
		return Promise.resolve();
	}
	if (value('new').length < 6) {
		m.className = 'tk-msg bad';
		m.textContent = '新密码至少 6 位';
		return Promise.resolve();
	}

	return fetch(L.url('admin', 'tk_passwd'), {
		method: 'POST',
		headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
		body: 'token=%s&action=%s&current=%s&new=%s'.format(
			encodeURIComponent(L.env.token || ''),
			encodeURIComponent(action),
			encodeURIComponent(value('current')),
			encodeURIComponent(value('new')))
	}).then(function (r) { return r.json(); }).then(function (res) {
		if (res && res.ok) {
			m.className = 'tk-msg ok';
			// The wording follows the action, not the account: when `admin` changes
			// its own password the reply also says "admin", and a name test would
			// claim the customer account was touched.
			m.textContent = action === 'operator'
				? '客户账号 admin 的密码已更新'
				: '密码已更新，下次登录请使用新密码';
			Object.keys(fields).forEach(function (k) {
				var el = document.getElementById(fields[k]);
				if (el) el.value = '';
			});
		} else {
			m.className = 'tk-msg bad';
			m.textContent = (res && res.error) || '修改失败';
		}
	});
}

function selfCard(me) {
	var fields = { current: 'self-current', new: 'self-new', confirm: 'self-confirm' };
	return E('div', { 'class': 'tk-card' }, [
		E('h3', {}, ['修改我的密码']),
		E('p', { 'class': 'tk-hint' }, ['当前登录账号：' + (me || '未知')]),
		field(fields.current, '当前密码'),
		field(fields.new, '新密码'),
		field(fields.confirm, '确认新密码'),
		E('div', { 'class': 'tk-actions' }, [
			E('button', {
				'class': 'cbi-button cbi-button-apply',
				'click': ui.createHandlerFn(null, function () { return submit('self', fields, 'self-msg'); })
			}, ['保存'])
		]),
		E('div', { 'class': 'tk-msg', 'id': 'self-msg' }, [])
	]);
}

function operatorCard() {
	var fields = { new: 'op-new', confirm: 'op-confirm' };
	return E('div', { 'class': 'tk-card' }, [
		E('h3', {}, ['修改客户账号密码']),
		E('p', { 'class': 'tk-hint' }, ['用于交给客户的 admin 账号。这一节只有 root 看得到。']),
		field(fields.new, '新密码'),
		field(fields.confirm, '确认新密码'),
		E('div', { 'class': 'tk-actions' }, [
			E('button', {
				'class': 'cbi-button cbi-button-apply',
				'click': ui.createHandlerFn(null, function () { return submit('operator', fields, 'op-msg'); })
			}, ['保存'])
		]),
		E('div', { 'class': 'tk-msg', 'id': 'op-msg' }, [])
	]);
}

return view.extend({
	load: function () {
		return fetch(L.url('admin', 'tk_passwd')).then(function (r) { return r.json(); })
			.catch(function () { return {}; });
	},

	render: function (who) {
		ensureStyle();
		var me = (who && who.user) || '';
		var canEditOperator = !!(who && who.can_edit_operator);
		return E('div', { 'class': 'tk-wrap' }, [
			selfCard(me),
			canEditOperator ? operatorCard() : ''
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
