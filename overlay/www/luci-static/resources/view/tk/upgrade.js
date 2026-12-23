// 系统升级：上传 IPK 或固件、从网址升级、恢复出厂设置。
//
// Written as a JS view for the same reason the overview and the password page
// are: this LuCI is a single-page app, and HTML that comes from a template
// action is inserted through innerHTML, where scripts never run - the upload
// progress and the reboot watch have to be real script.
//
// The file is uploaded in small chunks (base64 in a normal form post) rather
// than as one multipart upload: every post then stays far below the web
// server's body limit, the page can show real progress, and a flaky link can
// resume by sending the next chunk with its offset. Nothing is installed or
// flashed until the operator presses the matching button, and the firmware is
// validated (sysupgrade -T, which checks the image for this board without
// writing it) before that button becomes usable.
'use strict';
'require view';
'require ui';

// 64 KB per request: this stack answers 500 above ~64 KB and kills the worker
// (502) above ~128 KB, so the slice size is what the web server allows rather
// than what would be fastest.
var CHUNK = 64 * 1024;
var POLL_AFTER_FLASH = 5000;

var STYLE = '.tk-wrap{max-width:820px}' +
	'.tk-card{background:rgba(255,255,255,.035);border:1px solid rgba(255,255,255,.10);border-radius:14px;padding:18px 22px;margin:0 0 20px}' +
	'.tk-card h3{margin:0 0 6px;font-size:16px;font-weight:600}' +
	'.tk-hint{opacity:.65;font-size:13px;margin:0 0 14px;line-height:1.6}' +
	'.tk-row{display:flex;align-items:center;gap:14px;padding:7px 0;flex-wrap:wrap}' +
	'.tk-row label{width:110px;opacity:.75;font-size:13px}' +
	'.tk-row input[type=text],.tk-row input[type=file]{flex:1;min-width:220px;padding:7px 11px;border-radius:9px;border:1px solid rgba(255,255,255,.18);background:rgba(255,255,255,.05);color:inherit;font-size:13px}' +
	'.tk-actions{margin-top:12px;display:flex;align-items:center;gap:12px;flex-wrap:wrap}' +
	'.tk-msg{font-size:13px;margin-top:10px;white-space:pre-wrap;line-height:1.6}' +
	'.tk-msg.ok{color:#6ee7a0}.tk-msg.bad{color:#ff8a80}.tk-msg.busy{opacity:.75}' +
	'.tk-fact{display:flex;gap:10px;font-size:13px;padding:4px 0}.tk-fact b{opacity:.6;font-weight:400;min-width:96px}' +
	'.tk-bar{height:8px;border-radius:6px;background:rgba(255,255,255,.12);overflow:hidden;margin-top:12px;display:none}' +
	'.tk-bar>i{display:block;height:100%;width:0;background:#5e72e4;transition:width .2s}' +
	'.tk-danger{background:rgba(255,80,80,.08);border-color:rgba(255,80,80,.35)}' +
	'.tk-danger h3{color:#ff8a80}' +
	'.tk-warn{color:#ffcf70;font-size:13px;line-height:1.7;margin:0 0 12px}' +
	'.tk-pre{font-family:ui-monospace,Consolas,monospace;font-size:12px;background:rgba(0,0,0,.25);border-radius:9px;padding:10px 12px;margin-top:10px;max-height:220px;overflow:auto;white-space:pre-wrap}';

function ensureStyle() {
	if (document.getElementById('tk-upgrade-style')) return;
	var s = document.createElement('style');
	s.id = 'tk-upgrade-style';
	s.appendChild(document.createTextNode(STYLE));
	document.head.appendChild(s);
}

// A reply that is not JSON means the request never reached the endpoint: the
// web server answered with an error page (an oversized upload gets an HTML 502,
// an expired session an HTML 403). Saying so beats a bare parse error, and the
// reload hint is what actually fixes the stale-page case.
function parseReply(text, status) {
	try {
		return JSON.parse(text);
	} catch (e) {
		if (/<html/i.test(text)) {
			throw new Error('服务器返回了错误页（HTTP ' + status + '），通常是上传分片太大或会话过期。' +
				'请按 Ctrl+F5 强制刷新本页后再试。');
		}
		throw new Error('服务器返回了无法解析的内容（HTTP ' + status + '）：' + text.slice(0, 120));
	}
}

function post(path, fields) {
	var body = Object.keys(fields).map(function (k) {
		return encodeURIComponent(k) + '=' + encodeURIComponent(fields[k]);
	}).join('&');
	return fetch(L.url('admin', path), {
		method: 'POST',
		headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
		body: body
	}).then(function (r) {
		return r.text().then(function (t) { return parseReply(t, r.status); });
	});
}

function card(title, hint, children) {
	return E('div', { 'class': 'tk-card' }, [
		E('h3', {}, [title]),
		hint ? E('p', { 'class': 'tk-hint' }, [hint]) : '',
	].concat(children));
}

function fact(label, value) {
	return E('div', { 'class': 'tk-fact' }, [
		E('b', {}, [label]),
		E('span', {}, [value || '—'])
	]);
}

function progressBar(id) {
	return E('div', { 'class': 'tk-bar', 'id': id }, [E('i', {}, [])]);
}

function setProgress(id, ratio) {
	var bar = document.getElementById(id);
	if (!bar) return;
	bar.style.display = 'block';
	bar.firstChild.style.width = Math.round(ratio * 100) + '%';
}

function finishProgress(id) {
	var bar = document.getElementById(id);
	if (bar) bar.style.display = 'none';
}

function say(id, text, kind) {
	var el = document.getElementById(id);
	if (!el) return;
	el.className = 'tk-msg ' + (kind || '');
	el.textContent = text || '';
}

// Read one slice as base64 through a data url: btoa(String.fromCharCode(...))
// blows the argument limit somewhere around a few hundred kilobytes.
function sliceBase64(blob) {
	return new Promise(function (resolve, reject) {
		var reader = new FileReader();
		reader.onload = function () {
			var result = String(reader.result || '');
			resolve(result.slice(result.indexOf(',') + 1));
		};
		reader.onerror = function () { reject(new Error('读取文件失败')); };
		reader.readAsDataURL(blob);
	});
}

function uploadFile(kind, file, progressId, msgId) {
	var offset = 0;
	var total = file.size;
	var token = L.env.token || '';
	var retries = 0;
	var slice = CHUNK;

	function step() {
		if (offset >= total) return Promise.resolve({ received: total });
		var blob = file.slice(offset, Math.min(offset + slice, total));
		return sliceBase64(blob).then(function (data) {
			return post('tk_upgrade_chunk', {
				token: token, kind: kind, offset: offset, total: total,
				reset: offset === 0 ? '1' : '0', data: data
			});
		}).then(function (res) {
			if (res && res.error) {
				// The endpoint says how much it has, so a retry picks up there
				// rather than writing the slice twice.
				if (typeof res.received === 'number') offset = res.received;
				throw new Error(res.error);
			}
			retries = 0;
			offset = (res && res.received) || (offset + blob.size);
			setProgress(progressId, offset / total);
			say(msgId, '已上传 ' + Math.round(offset / 1024) + ' KB / ' + Math.round(total / 1024) + ' KB', 'busy');
			return step();
		}).catch(function (err) {
			// A dropped request (worker restarts are normal here) is not a reason
			// to throw the whole upload away - and if the server refused this
			// slice because it was too big, sending a smaller one is what works.
			retries++;
			if (retries > 4) throw err;
			if (slice > 8 * 1024) {
				slice = Math.floor(slice / 2);
				say(msgId, '分片改为 ' + Math.round(slice / 1024) + ' KB 后重试：' +
					String(err && err.message || err), 'busy');
			} else {
				say(msgId, '第 ' + retries + ' 次重试：' + String(err && err.message || err), 'busy');
			}
			return new Promise(function (resolve) { window.setTimeout(resolve, 800 * retries); })
				.then(function () { return step(); });
		});
	}

	return step();
}

function versionCard(info) {
	var kids = [
		fact('固件版本', (info.firmware.dist || '') + ' ' + (info.firmware.release || '') + ' ' + (info.firmware.revision || '')),
		fact('升级包版本', (info.package.name || '') + ' ' + (info.package.version || '')),
		fact('剩余内存', (info.tmp_free || 0) + ' KB')
	];
	if (info.last_install) {
		kids.push(E('div', { 'class': 'tk-msg busy' }, ['上次安装日志：\n' + info.last_install]));
	}
	var url = E('input', { 'type': 'text', 'value': info.manifest || '', 'placeholder': 'https://…/manifest.txt（可选）' });
	// What the manifest last offered: passed along so the router can refuse a
	// download whose version does not match what the operator was shown.
	var offered = '';
	var msg = E('div', { 'class': 'tk-msg', 'id': 'up-msg' }, []);
	kids.push(E('div', { 'class': 'tk-row' }, [
		E('label', {}, ['更新清单']),
		url
	]));
	kids.push(E('div', { 'class': 'tk-actions' }, [
		E('button', {
			'class': 'cbi-button cbi-button-action',
			'click': ui.createHandlerFn(null, function () {
				say('up-msg', '正在检查…', 'busy');
				return post('tk_upgrade_manifest', { token: L.env.token || '', url: url.value }).then(function (res) {
					if (res && res.error) { say('up-msg', res.error, 'bad'); return; }
					var lines = [];
					lines.push('当前版本：' + (res.current || '—'));
					lines.push('最新版本：' + (res.version || '—'));
					if (res.notes) lines.push('说明：' + res.notes);
					if (res.update_available) {
						lines.push('可以升级。点下面的「下载并安装」把它装到这台设备上。');
						offered = res.version || '';
						say('up-msg', lines.join('\n'), 'ok');
					} else {
						lines.push('已经是最新，或清单里没有可用的版本。');
						offered = '';
						say('up-msg', lines.join('\n'), 'busy');
					}
					var install = document.getElementById('up-install');
					if (install) install.style.display = res.update_available ? '' : 'none';
				}).catch(function (e) { say('up-msg', String(e), 'bad'); });
			})
		}, ['检查更新']),
		E('button', {
			'class': 'cbi-button cbi-button-apply', 'id': 'up-install', 'style': 'display:none',
			'click': ui.createHandlerFn(null, function () {
				say('up-msg', '正在下载并安装…', 'busy');
				return post('tk_upgrade_url', { token: L.env.token || '', url: url.value, kind: 'ipk', version: offered })
					.then(function (res) {
						if (res && res.error) { say('up-msg', res.error, 'bad'); return; }
						if (!res.ok) { say('up-msg', '下载失败：' + (res.log || ''), 'bad'); return; }
						return post('tk_upgrade_verify', { token: L.env.token || '', kind: 'ipk' })
							.then(function (v) {
								if (v && v.version && res.version_expected && v.version !== res.version_expected) {
									say('up-msg', '下载到的包版本(' + v.version + ')与清单(' + res.version_expected + ')不一致，已中止', 'bad');
									return;
								}
								if (!v || !v.valid) { say('up-msg', '下载到的不是本产品的升级包，已中止', 'bad'); return; }
								return post('tk_upgrade_apply', { token: L.env.token || '', kind: 'ipk' })
									.then(function (a) {
										say('up-msg', '安装完成：\n' + ((a && a.log) || '') + '\n页面将在 4 秒后刷新', 'ok');
										window.setTimeout(function () { location.reload(); }, 4000);
									});
							});
					}).catch(function (e) { say('up-msg', String(e), 'bad'); });
			})
		}, ['下载并安装'])
	]));
	kids.push(msg);
	return card('版本信息', '清单是一个纯文本文件，内容形如 version / ipk / sha256 / notes 四行。留空则不检查更新。', kids);
}

function ipkCard() {
	var input = E('input', { 'type': 'file', 'accept': '.ipk' });
	var msg = E('div', { 'class': 'tk-msg', 'id': 'ipk-msg' }, []);
	return card('上传升级包（IPK）', '用于更新引擎和页面，装完立即生效、不会重启路由器。绑定和节点配置不会被改动。安装过程会重启后台服务，页面刷新后可能需要重新登录。', [
		E('div', { 'class': 'tk-row' }, [E('label', {}, ['选择文件']), input]),
		progressBar('ipk-bar'),
		E('div', { 'class': 'tk-actions' }, [
			E('button', {
				'class': 'cbi-button cbi-button-apply',
				'click': ui.createHandlerFn(null, function () {
					var file = input.files && input.files[0];
					if (!file) { say('ipk-msg', '请先选择 IPK 文件', 'bad'); return Promise.resolve(); }
					say('ipk-msg', '开始上传…', 'busy');
					return uploadFile('ipk', file, 'ipk-bar', 'ipk-msg')
						.then(function () {
							finishProgress('ipk-bar');
							say('ipk-msg', '上传完成，正在校验…', 'busy');
							return post('tk_upgrade_verify', { token: L.env.token || '', kind: 'ipk' });
						})
						.then(function (v) {
							if (v && v.error) { say('ipk-msg', v.error, 'bad'); return; }
							if (!v || !v.valid) { say('ipk-msg', '这不像是本产品的升级包，已中止', 'bad'); return; }
							say('ipk-msg', '校验通过：' + v.pkg + ' ' + v.version + '，正在安装…', 'busy');
							return post('tk_upgrade_apply', { token: L.env.token || '', kind: 'ipk' }).then(function (a) {
								if (a && a.error) { say('ipk-msg', a.error, 'bad'); return; }
								say('ipk-msg', ((a && a.log) || '正在安装…') +
									'\n安装会重启后台服务，如果需要重新登录，属正常现象。', 'ok');
								window.setTimeout(function () { location.reload(); }, 9000);
							});
						}).catch(function (e) { say('ipk-msg', String(e), 'bad'); });
				})
			}, ['上传并安装'])
		]),
		msg
	]);
}

function firmwareCard() {
	var input = E('input', { 'type': 'file', 'accept': '.bin' });
	var keep = E('input', { 'type': 'checkbox', 'checked': true });
	var msg = E('div', { 'class': 'tk-msg', 'id': 'fw-msg' }, []);
	var verified = false;
	var flashBtn = E('button', {
		'class': 'cbi-button cbi-button-negative', 'disabled': true,
		'click': ui.createHandlerFn(null, function () {
			if (!window.confirm('确定要刷入这个固件吗？\n\n刷写过程中路由器会重启，期间不能断电。\n' +
				(keep.checked ? '将保留当前配置（绑定、节点、地址）。' : '不会保留配置：绑定、节点、Wi-Fi 名称和后台地址都会回到出厂状态。'))) {
				return Promise.resolve();
			}
			flashBtn.disabled = true;
			say('fw-msg', '正在提交升级并复核镜像…', 'busy');
			return post('tk_upgrade_apply', {
				token: L.env.token || '', kind: 'firmware', keep: keep.checked ? '1' : '0'
			}).then(function (res) {
				if (!res || !res.ok) {
					say('fw-msg', res && res.error || '升级任务未被接受，请刷新页面检查。', 'bad');
					flashBtn.disabled = false;
					return;
				}
				say('fw-msg', '升级任务已提交，正在准备备份和刷写。请保持供电，等待路由器重启。', 'busy');
				var tries = 0;
				var timer = window.setInterval(function () {
					tries++;
					fetch(L.url('admin', 'tk_upgrade_info'), { method: 'GET' })
						.then(function (r) { return r.json(); })
						.then(function (info) {
							if (info.boot_id && res.boot_id && info.boot_id !== res.boot_id) {
								window.clearInterval(timer);
								location.reload();
							} else if (typeof info.flash_exit === 'number') {
								window.clearInterval(timer);
								say('fw-msg', '升级任务已退出，路由器尚未重启。请检查日志：\n' + (info.flash_log || ''), 'bad');
								flashBtn.disabled = false;
							}
						})
						.catch(function () { /* still rebooting */ });
					if (tries > 90) {
						window.clearInterval(timer);
						say('fw-msg', '尚未确认路由器重启，请检查升级日志。新版管理地址可能为 https://路由器IP:666。', 'bad');
					}
				}, POLL_AFTER_FLASH);
			}).catch(function (error) {
				say('fw-msg', '暂时无法确认任务状态，请检查路由器后再操作：' + String(error), 'bad');
			});
		})
	}, ['刷入固件并重启']);
	var verifyBtn = E('button', {
		'class': 'cbi-button cbi-button-action',
		'click': ui.createHandlerFn(null, function () {
			var file = input.files && input.files[0];
			if (!file) { say('fw-msg', '请先选择固件文件（.bin）', 'bad'); return Promise.resolve(); }
			say('fw-msg', '开始上传…', 'busy');
			verified = false;
			flashBtn.disabled = true;
			return uploadFile('firmware', file, 'fw-bar', 'fw-msg')
				.then(function () {
					finishProgress('fw-bar');
					say('fw-msg', '上传完成，正在校验镜像（只校验，不写入）…', 'busy');
					return post('tk_upgrade_verify', { token: L.env.token || '', kind: 'firmware' });
				})
				.then(function (v) {
					if (v && v.error) { say('fw-msg', v.error, 'bad'); return; }
					var text = '大小 ' + Math.round((v.size || 0) / 1048576 * 10) / 10 + ' MB\n' +
						'sha256 ' + (v.sha256 || '') + '\n' +
						(v.valid ? '镜像校验通过，可以刷入。' : '镜像校验未通过，请确认选的是 sysupgrade 固件。') +
						(v.detail ? '\n\n' + v.detail : '');
					say('fw-msg', text, v.valid ? 'ok' : 'bad');
					verified = !!v.valid;
					flashBtn.disabled = !verified;
				}).catch(function (e) { say('fw-msg', String(e), 'bad'); });
		})
	}, ['上传并校验']);
	var msgBox = E('div', { 'class': 'tk-msg', 'id': 'fw-msg' }, []);
	return card('上传固件（.bin）', '用于整机升级。上传后先校验（含机型校验，不会写入），通过后再由你点刷入。', [
		E('div', { 'class': 'tk-row' }, [E('label', {}, ['固件文件']), input]),
		E('div', { 'class': 'tk-row' }, [E('label', {}, ['保留配置']), keep,
			E('span', { 'class': 'tk-hint', 'style': 'margin:0' }, ['不勾选则恢复出厂状态（绑定、节点、Wi-Fi 名称、后台地址都会重置）'])]),
		progressBar('fw-bar'),
		E('div', { 'class': 'tk-actions' }, [verifyBtn, flashBtn]),
		msgBox
	]);
}

function resetCard() {
	var input = E('input', { 'type': 'text', 'placeholder': '输入 RESET 确认' });
	return E('div', { 'class': 'tk-card tk-danger' }, [
		E('h3', {}, ['恢复出厂设置']),
		E('p', { 'class': 'tk-warn' }, [
			'会把这台路由器恢复到出厂状态：所有手机绑定、节点、Wi-Fi 名称和密码、后台地址、账号密码全部清除，' +
			'然后自动重启。恢复后 SSH 会回到关闭、Wi-Fi 回到出厂名称。这个操作无法撤销。'
		]),
		E('div', { 'class': 'tk-row' }, [E('label', {}, ['确认']), input]),
		E('div', { 'class': 'tk-actions' }, [
			E('button', {
				'class': 'cbi-button cbi-button-remove',
				'click': ui.createHandlerFn(null, function () {
					if ((input.value || '').trim().toUpperCase() !== 'RESET') {
						say('reset-msg', '请在上面的输入框里输入 RESET', 'bad');
						return Promise.resolve();
					}
					if (!window.confirm('最后一次确认：恢复出厂设置会清除全部配置并重启，确定继续吗？')) {
						return Promise.resolve();
					}
					return post('tk_upgrade_reset', { token: L.env.token || '', confirm: 'RESET' })
						.then(function (res) {
							if (res && res.error) { say('reset-msg', res.error, 'bad'); return; }
							say('reset-msg', '已执行恢复出厂设置，路由器正在重启。' +
								'约 2 分钟后请用 10.5.0.1 打开后台，按出厂信息重新配置。', 'ok');
						});
				})
			}, ['恢复出厂设置'])
		]),
		E('div', { 'class': 'tk-msg', 'id': 'reset-msg' }, [])
	]);
}

function backupCard() {
	var picker = E('input', { 'type': 'file', 'accept': '.tar.gz,.tgz' });
	return card('备份 / 恢复', '备份包含全部节点、全部手机绑定和每台设备的部署配置；' +
		'恢复前会自动把当前状态留一份到路由器（/root/tk-backup-auto-…）。', [
		E('div', { 'class': 'tk-actions' }, [
			E('button', {
				'class': 'cbi-button cbi-button-apply',
				'click': ui.createHandlerFn(null, function () {
					say('backup-msg', '正在打包，浏览器随后开始下载…', 'busy');
					window.location = L.url('admin', 'tk_backup_download');
					window.setTimeout(function () {
						say('backup-msg', '备份已生成并开始下载（看浏览器的下载列表）。', 'ok');
					}, 1500);
					return Promise.resolve();
				})
			}, ['导出备份'])
		]),
		E('div', { 'class': 'tk-row' }, [E('label', {}, ['备份文件']), picker]),
		progressBar('backup-bar'),
		E('div', { 'class': 'tk-actions' }, [
			E('button', {
				'class': 'cbi-button cbi-button-apply',
				'click': ui.createHandlerFn(null, function () {
					var file = picker.files && picker.files[0];
					if (!file) {
						say('backup-msg', '请先选择一个备份文件（.tar.gz）', 'bad');
						return Promise.resolve();
					}
					if (!window.confirm('恢复会覆盖这台路由器现有的全部节点与手机绑定，确定继续吗？')) {
						return Promise.resolve();
					}
					say('backup-msg', '正在上传备份…', 'busy');
					return uploadFile('backup', file, 'backup-bar', 'backup-msg')
						.then(function () {
							return post('tk_backup_restore', { token: L.env.token || '' });
						})
						.then(function (res) {
							if (res && res.error) { say('backup-msg', res.error, 'bad'); return; }
							say('backup-msg', '已恢复（当前状态留在了 ' + (res.auto_backup || '/root') + '）。' +
								'设备正在按备份重新部署，稍后刷新本页查看。', 'ok');
							window.setTimeout(function () { location.reload(); }, 6000);
						})
						.catch(function (e) { say('backup-msg', String(e), 'bad'); });
				})
			}, ['上传并恢复'])
		]),
		E('div', { 'class': 'tk-msg', 'id': 'backup-msg' }, [])
	]);
}

return view.extend({
	load: function () {
		return fetch(L.url('admin', 'tk_upgrade_info'), { method: 'GET' })
			.then(function (r) { return r.json(); })
			.catch(function () { return {}; });
	},

	render: function (info) {
		ensureStyle();
		info = info || {};
		if (!info.is_root) {
			return E('div', { 'class': 'tk-wrap' }, [
				card('系统升级', '这一页只有操作员（root）账号可以使用。', [])
			]);
		}
		return E('div', { 'class': 'tk-wrap' }, [
			versionCard(info),
			ipkCard(),
			firmwareCard(),
			backupCard(),
			resetCard()
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
