<script setup lang="ts">
import { computed, ref } from 'vue';

export type NodeRecord = { id: string; label: string; protocol: string; selectable: boolean; relayEligible?: boolean };

const props = defineProps<{
  nodes: NodeRecord[] | null;
  nodePage: string;
  nodeEdit: string;
  nodeMutation: string;
  nodeImport: string;
  socksImport: string;
  token: string;
}>();
const emit = defineEmits<{ reload: [] }>();
const query = ref('');
const protocol = ref('');
const links = ref('');
const importing = ref(false);
const message = ref('');
const failed = ref(false);
const showImport = ref(false);
const editing = ref<NodeRecord | null>(null);
const draftName = ref('');
const modifying = ref(false);
type NodeDetails = {
  address: string; port: string; protocol: string;
  userEditable: boolean; passwordEditable: boolean; uuidEditable: boolean;
  advanced?: Record<string,string>;
};
const detail = ref<{ node: NodeRecord; baseline: NodeDetails } | null>(null);
const advancedDraft = ref<Record<string,string>>({});
const flags = [
  {key:'tls', label:'TLS'}, {key:'reality', label:'Reality'}, {key:'utls', label:'uTLS'},
];
const advancedSelects = [
  {key:'transport',label:'传输方式',options:['raw','tcp','mkcp','ws','grpc','httpupgrade','xhttp']},
  {key:'fingerprint',label:'浏览器指纹',options:['chrome','firefox','edge','safari','360','qq','ios','android','random','randomized','unsafe']},
  {key:'alpn',label:'ALPN',options:['default','h3','h2','h3,h2','http/1.1','h2,http/1.1','h3,h2,http/1.1']},
];
const advancedText = [
  {key:'tls_serverName',label:'TLS 服务器名称（SNI）',mode:''},
  {key:'reality_publicKey',label:'Reality 公钥',mode:'reality'},
  {key:'reality_shortId',label:'Reality Short ID',mode:'reality'},
  {key:'reality_spiderX',label:'Reality Spider X',mode:'reality'},
  {key:'ws_host',label:'WebSocket Host',mode:'ws'},
  {key:'ws_path',label:'WebSocket 路径',mode:'ws'},
  {key:'grpc_serviceName',label:'gRPC 服务名',mode:'grpc'},
  {key:'httpupgrade_host',label:'HTTP Upgrade Host',mode:'httpupgrade'},
  {key:'httpupgrade_path',label:'HTTP Upgrade 路径',mode:'httpupgrade'},
  {key:'xhttp_host',label:'XHTTP Host',mode:'xhttp'},
  {key:'xhttp_path',label:'XHTTP 路径',mode:'xhttp'},
];
const shownAdvancedText = computed(() => advancedText.filter(field =>
  !field.mode || (field.mode==='reality' ? advancedDraft.value.reality==='1' : advancedDraft.value.transport===field.mode)
));
const detailForm = ref({ address: '', port: '', replaceUser: false, username: '',
  replacePassword: false, password: '', replaceId: false, uuid: '' });

function requestData(node: NodeRecord, op: string) {
  const form = new FormData();
  form.set('op', op);
  form.set('id', node.id);
  form.set('expected', node.label);
  form.set('token', props.token);
  return form;
}

async function openDetails(node: NodeRecord) {
  if (modifying.value || importing.value || !props.nodeMutation || !props.token) return;
  modifying.value = true;
  message.value = '';
  try {
    const response = await fetch(props.nodeMutation, {
      method: 'POST', body: requestData(node, 'details'), redirect: 'error', signal: AbortSignal.timeout(12000),
    });
    const result: {ok?: boolean; details?: NodeDetails; error?: string} = await response.json();
    if (!response.ok || !result.ok || !result.details || typeof result.details.address !== 'string'
      || typeof result.details.port !== 'string' || typeof result.details.protocol !== 'string') {
      failed.value = true;
      message.value = result.error === 'unsupported' ? '这个节点的高级设置请在原页面处理。' : '无法读取节点设置，请刷新后重试。';
      return;
    }
    editing.value = null;
    detail.value = { node, baseline: result.details };
    advancedDraft.value = { ...(result.details.advanced ?? {}) };
    detailForm.value = {address: result.details.address, port: result.details.port,
      replaceUser: false, username: '', replacePassword: false, password: '', replaceId: false, uuid: ''};
  } catch {
    failed.value = true;
    message.value = '无法读取节点设置，请重试。';
  } finally {
    modifying.value = false;
  }
}

function closeDetails() {
  detail.value = null;
  advancedDraft.value = {};
  detailForm.value.password = '';
  detailForm.value.uuid = '';
  detailForm.value.username = '';
}

async function saveDetails() {
  const current = detail.value;
  if (!current || modifying.value || importing.value) return;
  const { baseline, node } = current;
  const draft = detailForm.value;
  const form = requestData(node, 'update_endpoint');
  form.set('old_address', baseline.address);
  form.set('old_port', baseline.port);
  form.set('protocol', baseline.protocol);
  form.set('address', draft.address.trim());
  form.set('port', String(draft.port).trim());
  for (const [key,value] of Object.entries(advancedDraft.value)) {
    const previous = baseline.advanced?.[key] ?? '';
    if (value !== previous) {
      form.set('advanced_' + key,value);
      form.set('old_advanced_' + key,previous);
    }
  }
  if (draft.replaceUser) { form.set('change_username', '1'); form.set('username', draft.username); }
  if (draft.replacePassword) { form.set('change_password', '1'); form.set('password', draft.password); }
  if (draft.replaceId) { form.set('change_uuid', '1'); form.set('uuid', draft.uuid.trim()); }
  modifying.value = true;
  failed.value = false;
  message.value = '正在保存…';
  try {
    const response = await fetch(props.nodeMutation, {
      method: 'POST', body: form, redirect: 'error', signal: AbortSignal.timeout(12000),
    });
    const result: {ok?: boolean; error?: string} = await response.json();
    if (!response.ok || !result.ok) {
      failed.value = true;
      message.value = result.error === 'stale' ? '节点已被改动，请刷新后重试。'
        : result.error === 'endpoint' ? '请检查服务器地址和端口。'
        : result.error === 'credential' ? '请检查输入的凭据。'
        : result.error === 'advanced' ? '请检查 TLS、Reality 或传输参数。' : '未能保存节点设置。';
      return;
    }
    closeDetails();
    message.value = '节点设置已保存，代理会按增量流程应用';
    emit('reload');
  } catch {
    failed.value = true;
    message.value = '未收到保存结果，请刷新核对。';
  } finally {
    modifying.value = false;
  }
}

function rename(node: NodeRecord) {
  closeDetails();
  editing.value = node;
  draftName.value = node.label;
  message.value = '';
}

async function changeNode(node: NodeRecord, op: 'rename' | 'delete') {
  if (modifying.value || importing.value || !props.nodeMutation || !props.token) return;
  if (op === 'delete' && !window.confirm('删除节点「' + node.label + '」？')) return;
  modifying.value = true;
  failed.value = false;
  message.value = '正在保存…';
  try {
    const form = new FormData();
    form.set('op', op);
    form.set('id', node.id);
    form.set('expected', node.label);
    form.set('token', props.token);
    if (op === 'rename') form.set('name', draftName.value.trim());
    const response = await fetch(props.nodeMutation, {
      method: 'POST', body: form, redirect: 'error', signal: AbortSignal.timeout(12000),
    });
    const result: {ok?: boolean; error?: string} = await response.json();
    if (!response.ok || result.ok !== true) {
      failed.value = true;
      message.value = result.error === 'referenced' ? '该节点仍被绑定、中转或其他配置引用，无法删除。'
        : result.error === 'stale' || result.error === 'missing' ? '节点已被改动，请刷新后重试。'
        : result.error === 'anonymous' ? '这个旧节点需要在原节点管理页处理。'
        : result.error === 'pending' ? '还有未应用的节点改动，请先处理。' : '节点操作未成功。';
      return;
    }
    editing.value = null;
    message.value = op === 'rename' ? '节点名称已更新' : '节点已删除';
    emit('reload');
  } catch {
    failed.value = true;
    message.value = '未收到保存结果，请刷新节点列表确认。';
  } finally {
    modifying.value = false;
  }
}
const supported = new Set(['vless', 'vmess', 'ss', 'ssr', 'trojan', 'hysteria2', 'hy2', 'tuic', 'anytls']);
const protocols = computed(() => [...new Set((props.nodes ?? []).map(node => node.protocol).filter(Boolean))].sort());
const rows = computed(() => {
  const term = query.value.trim().toLowerCase();
  return (props.nodes ?? []).filter(node =>
    (!protocol.value || node.protocol === protocol.value)
    && [node.id, node.label, node.protocol].some(value => value.toLowerCase().includes(term))
  );
});

async function importNodes() {
  if (importing.value || modifying.value || !props.token) return;
  failed.value = true;
  const list = links.value.split(/\r?\n/).map(line => line.trim()).filter(Boolean);
  if (!list.length) {
    message.value = '请粘贴节点分享链接。';
    return;
  }
  const scheme = (line: string) => (line.match(/^([\w]+)\\?:\/\//)?.[1] ?? '').toLowerCase();
  const socks = list.every(line => ['socks', 'socks5'].includes(scheme(line)));
  const share = list.every(line => supported.has(scheme(line)) && !line.includes('\\://'));
  const endpoint = socks ? props.socksImport : props.nodeImport;
  if ((!socks && !share) || !endpoint) {
    message.value = '请分批导入 SOCKS5 和其他节点，每行一个分享链接。订阅地址不支持导入。';
    return;
  }
  const chunk = list.join('\n');
  if (new TextEncoder().encode(chunk).length > 131072) {
    message.value = '这批链接太长，请分批导入。';
    return;
  }
  importing.value = true;
  failed.value = false;
  message.value = '正在导入…';
  try {
    const data = new FormData();
    data.set('token', props.token);
    if (socks) {
      data.set('links', chunk);
    } else {
      data.set('chunk', chunk);
      data.set('chunk_index', '0');
      data.set('total_chunks', '1');
      data.set('auto_start', '0');
    }
    const response = await fetch(endpoint, {
      method: 'POST', body: data, redirect: 'error', signal: AbortSignal.timeout(20000),
    });
    const result: { code?: number; ok?: boolean; error?: string; line?: number } = await response.json();
    if (!response.ok || (socks ? result.ok !== true : result.code !== 1)) {
      message.value = result.error === 'link' && Number.isInteger(result.line)
        ? '第 ' + result.line + ' 行链接无效，本批未导入。'
        : result.error === 'pending' ? '节点管理有待应用的改动，请处理后再导入。'
        : '导入未成功，请检查链接格式和节点协议。';
      failed.value = true;
      return;
    }
    links.value = '';
    showImport.value = false;
    message.value = '导入成功';
    emit('reload');
  } catch {
    failed.value = true;
    message.value = '未收到导入结果，请刷新节点列表确认。';
  } finally {
    importing.value = false;
  }
}
</script>

<template>
  <section class="status-card" aria-labelledby="tk-node-title">
    <header class="card-header">
      <h2 id="tk-node-title">节点管理</h2>
      <button type="button" @click="emit('reload')">刷新</button>
    </header>
    <div class="binding-controls">
      <label>搜索节点 <input v-model="query" type="search" placeholder="名称、编号或协议"></label>
      <label>协议
        <select v-model="protocol" aria-label="节点协议">
          <option value="">全部</option>
          <option v-for="type in protocols" :key="type" :value="type">{{ type }}</option>
        </select>
      </label>
      <button v-if="token && (nodeImport || socksImport)" type="button" :disabled="importing" @click="showImport = !showImport">导入节点</button>
      <a v-if="nodePage" :href="nodePage">打开原节点管理</a>
    </div>
    <form v-if="showImport" class="binding-editor" @submit.prevent="importNodes">
      <label>节点分享链接
        <textarea v-model="links" rows="5" spellcheck="false" autocomplete="off" placeholder="每行一个链接"></textarea>
      </label>
      <div><button type="submit" :disabled="importing">确认导入</button></div>
    </form>
    <form v-if="editing" class="binding-editor" @submit.prevent="changeNode(editing, 'rename')">
      <label>新名称 <input v-model="draftName" maxlength="255" required></label>
      <div class="binding-editor-actions">
        <button type="submit" :disabled="modifying || !draftName.trim()">保存名称</button>
        <button type="button" :disabled="modifying" @click="editing = null">取消</button>
      </div>
    </form>
    <form v-if="detail" class="binding-editor" @submit.prevent="saveDetails" autocomplete="off">
      <h3>{{ detail.node.label }} · 节点设置</h3>
      <label>服务器地址 <input v-model="detailForm.address" maxlength="253" required></label>
      <label>端口 <input v-model="detailForm.port" type="number" min="1" max="65535" required></label>
      <details v-if="detail.baseline.advanced" class="node-advanced">
        <summary>传输与 TLS</summary>
        <label v-for="field in flags" :key="field.key" class="secret-choice">
          <input type="checkbox" :checked="advancedDraft[field.key]==='1'"
            @change="advancedDraft[field.key]=($event.target as HTMLInputElement).checked ? '1' : '0'">
          启用 {{ field.label }}
        </label>
        <label v-for="field in advancedSelects" :key="field.key">{{ field.label }}
          <select v-model="advancedDraft[field.key]">
            <option value="">默认</option>
            <option v-if="advancedDraft[field.key] && !field.options.includes(advancedDraft[field.key] ?? '')" :value="advancedDraft[field.key]">
              {{ advancedDraft[field.key] }}（已有设置）
            </option>
            <option v-for="option in field.options" :key="option" :value="option">{{ option }}</option>
          </select>
        </label>
        <label v-for="field in shownAdvancedText" :key="field.key">{{ field.label }}
          <input v-model="advancedDraft[field.key]" maxlength="1024">
        </label>
      </details>
      <label v-if="detail.baseline.userEditable" class="secret-choice">
        <input v-model="detailForm.replaceUser" type="checkbox"> 更新用户名
      </label>
      <label v-if="detailForm.replaceUser">新用户名 <input v-model="detailForm.username" maxlength="255"></label>
      <label v-if="detail.baseline.passwordEditable" class="secret-choice">
        <input v-model="detailForm.replacePassword" type="checkbox"> 更新密码
      </label>
      <label v-if="detailForm.replacePassword">新密码 <input v-model="detailForm.password" type="password" autocomplete="new-password"></label>
      <label v-if="detail.baseline.uuidEditable" class="secret-choice">
        <input v-model="detailForm.replaceId" type="checkbox"> 更新用户 ID
      </label>
      <label v-if="detailForm.replaceId">新用户 ID <input v-model="detailForm.uuid" maxlength="36" required></label>
      <div class="binding-editor-actions">
        <button type="submit" :disabled="modifying">保存设置</button>
        <button type="button" :disabled="modifying" @click="closeDetails">取消</button>
      </div>
    </form>
    <p v-if="message" :class="{offline: failed}" role="status">{{ message }}</p>
    <p v-if="nodes === null" class="offline">暂时无法读取节点</p>
    <p v-else-if="!rows.length">{{ query || protocol ? '没有匹配的节点' : '暂无节点' }}</p>
    <div v-else class="binding-table">
      <table>
        <thead><tr><th>名称</th><th>协议</th><th>配置检查</th><th v-if="nodeEdit || nodeMutation">操作</th></tr></thead>
        <tbody>
          <tr v-for="node in rows" :key="node.id">
            <td>{{ node.label }}</td><td>{{ node.protocol || '—' }}</td>
            <td :class="{offline: !node.selectable}">{{ node.selectable ? '配置可用' : '配置有误' }}</td>
                        <td v-if="nodeEdit || nodeMutation" class="node-actions">
              <button v-if="nodeMutation && token" type="button" :disabled="modifying || importing" @click="rename(node)">改名称</button>
                            <button v-if="nodeMutation && token" type="button" :disabled="modifying || importing" @click="openDetails(node)">详细设置</button>
              <a v-if="nodeEdit" :href="nodeEdit + '/' + encodeURIComponent(node.id)">高级设置</a>
              <button v-if="nodeMutation && token" type="button" :disabled="modifying || importing" @click="changeNode(node, 'delete')">删除</button>
            </td>
          </tr>
        </tbody>
      </table>
    </div>
  </section>
</template>

<style scoped>
select, textarea, input {background:#111a27;color:inherit;border:1px solid #405774;border-radius:6px;padding:7px;}
a {color:#a4dff7;}
.node-actions > * + * {margin-left:8px;}
.binding-editor .secret-choice {display:flex;align-items:center;gap:6px;}
.node-advanced {padding:10px 0;}
.node-advanced label {margin-top:8px;}
</style>
