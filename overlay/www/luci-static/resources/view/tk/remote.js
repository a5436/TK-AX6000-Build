'use strict';
'require view';
'require poll';
'require ui';

function getStatus() {
    return fetch(L.url('admin', 'tk_remote_status'), { cache: 'no-store' }).then(function (response) {
        return response.json();
    });
}

return view.extend({
    load: getStatus,
    render: function (initial) {
        var name = E('input', { id: 'tk-remote-hostname', type: 'text', maxlength: 63, value: initial.hostname || '',
            autocomplete: 'off' });
        var state = E('p', { 'class': 'tk-remote-state' });
        var address = E('p', { 'class': 'tk-remote-address' });
        var authorization = E('p', { 'class': 'tk-remote-authorization' });
        var message = E('p', { role: 'status', style: 'overflow-wrap:anywhere' });
        function update(info) {
            var states = {Running: '已连接', NeedsLogin: '等待授权', NeedsMachineAuth: '等待管理员批准',
                Stopped: '服务未连接', Starting: '正在连接'};
            state.textContent = 'Tailscale · ' + (info.error || states[info.state] || info.state || '未知');
            state.classList.toggle('is-connected', !info.error && info.state === 'Running');
            state.classList.toggle('is-pending', !info.error && ['NeedsLogin', 'NeedsMachineAuth', 'Starting'].includes(info.state));
            state.classList.toggle('is-error', !!info.error);
            address.replaceChildren();
            authorization.replaceChildren();
            if (info.access_url) {
                address.appendChild(E('span', {}, ['远程管理地址：']));
                address.appendChild(E('a', { href: info.access_url, target: '_blank', rel: 'noopener noreferrer' }, [info.access_url]));
            }
            if (info.auth_url) {
                authorization.appendChild(E('a', { href: info.auth_url, target: '_blank', rel: 'noopener noreferrer',
                    'class': 'cbi-button cbi-button-apply' }, ['打开 Tailscale 授权页面']));
            }
            login.disabled = !!info.error || !info.installed || info.state === 'Running' || info.job_busy;
            save.disabled = !!info.error || !info.installed || info.job_busy;
            if (info.message) message.textContent = info.message;
            else if (info.state === 'Running') message.textContent = '授权已完成，可以通过远程管理地址访问。';
            else if (info.auth_url) message.textContent = '请打开授权页面，用你的 Tailscale 账号确认这台路由器。';
        }
        function submit(action) {
            message.textContent = '正在处理…';
            login.disabled = save.disabled = true;
            return fetch(L.url('admin', 'tk_remote_action'), {
                method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
                body: new URLSearchParams({ token: L.env.token || '', action: action, hostname: name.value }).toString()
            }).then(function (response) { return response.json(); }).then(function (result) {
                message.textContent = result.error || (action === 'login' ? '正在获取授权链接，请稍候。' : '正在保存设备名称…');
                return getStatus().then(update);
            }).catch(function (error) {
                message.textContent = '操作失败：' + String(error);
                login.disabled = save.disabled = false;
            });
        }
        var login = E('button', { 'class': 'cbi-button cbi-button-apply',
            click: ui.createHandlerFn(null, function () { return submit('login'); }) }, ['开始授权']);
        var save = E('button', { 'class': 'cbi-button cbi-button-save',
            click: ui.createHandlerFn(null, function () { return submit('name'); }) }, ['保存设备名称']);
        var page = E('div', { 'class': 'cbi-map tk-remote-page' }, [
            E('div', { 'class': 'tk-remote-head' }, [E('h2', {}, ['远程管理']), state]),
            E('div', { 'class': 'cbi-section' }, [
                E('div', { 'class': 'tk-remote-name' }, [
                    E('label', { 'for': 'tk-remote-hostname' }, ['设备名称']), name
                ]),
                E('p', { 'class': 'cbi-value-description' }, ['使用英文字母、数字和连字符，例如 TK-AX6000-001。']),
                E('div', { 'class': 'tk-remote-actions' }, [login, save]),
                authorization, address, message
            ]),
            E('p', { 'class': 'cbi-value-description' }, ['每台路由器单独授权。访问端也需连接 Tailscale，并获得该设备 TCP 666 的访问权限。LuCI 仍需账号密码登录。'])
        ]);
        update(initial);
        poll.add(function () { return getStatus().then(update).catch(function () {
            state.textContent = '暂时无法读取远程管理状态';
            state.classList.remove('is-connected', 'is-pending');
            state.classList.add('is-error');
        }); }, 5);
        return page;
    },
    handleSaveApply: null,
    handleSave: null,
    handleReset: null
});
