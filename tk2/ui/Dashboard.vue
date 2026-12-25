<script setup lang="ts">
import { computed, onMounted, onUnmounted, ref } from 'vue';
import NodeManager, { type NodeRecord } from './NodeManager.vue';

const props = defineProps<{ endpoint: string; events: string; bindingsEndpoint: string; manageBindings: string; token: string; applyEndpoint: string; confirmEndpoint: string; nodePage: string; nodeEdit: string; nodeMutation: string; nodeImport: string; socksImport: string }>();
const budget = ref<number | null>(null);
const detection = ref<number | null>(null);
const memoryProtection = ref<boolean | null>(null);
type RuntimeDevice = { guard?: string; proxy?: string; node?: string };
type RuntimeSnapshot = { devices?: Record<string, RuntimeDevice>; guardDrops?: number | null };
const runtime = ref<RuntimeSnapshot | null>(null);
type TrafficSnapshot = {downloadBytes: number; uploadBytes: number; downloadPerSecond?: number | null; uploadPerSecond?: number | null};
const traffic = ref<TrafficSnapshot | null>(null);

function formatBytes(value: number) {
  const index = Math.max(0, Math.min(3, Math.floor(Math.log(Math.max(1, value)) / Math.log(1024))));
  return (value / 1024 ** index).toFixed(index === 0 ? 0 : 1) + ' ' + ['B', 'KB', 'MB', 'GB'][index];
}

function formatRate(value?: number | null) {
  return typeof value === 'number' && Number.isFinite(value) && value >= 0
    ? formatBytes(value) + '/s' : '—';
}
const proxyLabels: Record<string, string> = {
  passed: '最近探测通过', checking: '等待探测', relay: '中转异常', landing: '落地异常',
  dns: 'DNS 异常', unreachable: '链路异常', process: '代理进程异常',
};
const guardLabels: Record<string, string> = {
  protected: '防直连已保护', checking: '防直连待确认', review: '防直连需检查',
};

function deviceStatus(mac: string, node: string) {
  if (!mac) return '';
  const state = runtime.value?.devices?.[mac.toLowerCase()];
  const guard = guardLabels[state?.guard ?? ''] ?? '防直连待确认';
  const proxy = !node ? '未选择节点'
    : state?.node !== node ? '等待应用或检测' : proxyLabels[state.proxy ?? ''] ?? '等待探测';
  return guard + ' · ' + proxy;
}
const state = ref<'loading' | 'online' | 'offline'>('loading');
let timer: ReturnType<typeof setTimeout> | undefined;
let active = true;
let stream: EventSource | undefined;
let lastEventAt = 0;

function showStatus(raw: unknown) {
  const status = raw as { deploymentLimit?: unknown; detectionLimit?: unknown; memoryProtection?: unknown; runtime?: RuntimeSnapshot; traffic?: TrafficSnapshot } | null;
  const limit = status?.deploymentLimit;
  if (typeof limit !== 'number' || !Number.isInteger(limit) || limit < 1) return false;
  budget.value = limit;
  const probeLimit = status?.detectionLimit;
  detection.value = typeof probeLimit === 'number' && Number.isInteger(probeLimit) && probeLimit > 0 ? probeLimit : null;
  memoryProtection.value = typeof status?.memoryProtection === 'boolean' ? status.memoryProtection : null;
  runtime.value = status?.runtime && typeof status.runtime === 'object' ? status.runtime : null;
  const counters = status?.traffic;
  traffic.value = counters && [counters.downloadBytes, counters.uploadBytes]
    .every(value => Number.isFinite(value) && value >= 0) ? counters : null;
  state.value = 'online';
  return true;
}
let request: AbortController | undefined;

async function refresh() {
  if (Date.now() - lastEventAt < 8000) {
    timer = setTimeout(refresh, 5000);
    return;
  }
  const snapshotStartedAt = Date.now();
  request = new AbortController();
  const timeout = setTimeout(() => request?.abort(), 3500);
  try {
    const response = await fetch(props.endpoint, { cache: 'no-store', signal: request.signal });
    if (!response.ok) throw new Error('Status unavailable');
    const data: unknown = await response.json();
    if (lastEventAt < snapshotStartedAt && !showStatus(data)) throw new Error('Invalid status');
  } catch {
    if (lastEventAt >= snapshotStartedAt) return;
    budget.value = null;
    detection.value = null;
    memoryProtection.value = null;
    runtime.value = null;
    traffic.value = null;
    state.value = 'offline';
  } finally {
    clearTimeout(timeout);
    if (active) timer = setTimeout(refresh, 5000);
  }
}

type BindingEntry = { id: string; name: string; mac: string; mac2: string; node: string };

type NodeChoice = { id: string; label: string };

type RelaySettings = {enabled:boolean; autoSwitch:boolean; node:string};
type BindingSummary = {
  relay?: RelaySettings;
  nodes: NodeChoice[] | null;
  nodeInventory: NodeRecord[] | null;
  entries: BindingEntry[];
  rules: number;
  boundRules: number;
  devices: number;
  duplicateMacs: number;
  invalidMacFields: number;
};

const bindings = ref<BindingSummary | null>(null);
const bindingLoading = ref(false);
const query = ref('');
const original = ref<BindingEntry | null>(null);
const creating = ref(false);
const edit = ref({ name: '', mac: '', mac2: '', node: '' });
const submitting = ref(false);
const relayOriginal = ref<RelaySettings | null>(null);
const relayEdit = ref<RelaySettings | null>(null);
const relayOptions = computed(() => (bindings.value?.nodeInventory ?? []).filter(node => node.relayEligible === true));

function openRelay() {
  if (submitting.value || !bindings.value?.relay) return;
  relayOriginal.value = { ...bindings.value.relay };
  relayEdit.value = { ...bindings.value.relay };
}

async function saveRelay() {
  if (!relayOriginal.value || !relayEdit.value) return;
  const form = new FormData();
  form.set('cbi.submit','1');
  form.set('token',props.token);
  form.set('tk_binding_action','relay');
  form.set('tk_relay_snapshot',JSON.stringify(relayOriginal.value));
  form.set('tk_relay_enabled',relayEdit.value.enabled ? '1' : '0');
  form.set('tk_relay_auto',relayEdit.value.enabled && relayEdit.value.node && relayEdit.value.autoSwitch ? '1' : '0');
  form.set('tk_relay_node',relayEdit.value.node);
  await applyBinding(form);
}

async function moveBinding(row: BindingEntry, direction: -1 | 1) {
  if (submitting.value || query.value.trim() || !bindings.value) return;
  const before = bindings.value.entries.map(entry => entry.id);
  const index = before.indexOf(row.id);
  if (index < 0 || !before[index + direction]) return;
  const form = new FormData();
  form.set('cbi.submit','1');
  form.set('token',props.token);
  form.set('tk_binding_action','order');
  form.set('tk_binding_order',JSON.stringify({before,id:row.id,direction}));
  await applyBinding(form);
}
const saveMessage = ref('');
const saveFailed = ref(false);

async function saveBinding(event: SubmitEvent) {
  if (submitting.value || (!original.value && !creating.value)) return;
  const form = event.currentTarget as HTMLFormElement;
  const row = original.value;
  if (row && edit.value.name === row.name && edit.value.mac === row.mac && edit.value.mac2 === row.mac2 && edit.value.node === row.node) {
    original.value = null;
    return;
  }
  if (!edit.value.node && (edit.value.mac || edit.value.mac2) &&
      (!row || row.node || edit.value.mac !== row.mac || edit.value.mac2 !== row.mac2)
      && !window.confirm('这条绑定未选择节点，保存后该设备将保持断网。继续吗？')) return;
  await applyBinding(new FormData(form));
}

function newBinding() {
  if (submitting.value) return;
  original.value = null;
  creating.value = true;
  edit.value = {name:'',mac:'',mac2:'',node:''};
  saveMessage.value = '';
}

async function removeBinding(row: BindingEntry) {
  if (submitting.value || !window.confirm('删除绑定「' + (row.name || row.mac || row.mac2 || '未命名') + '」？')) return;
  const form = new FormData();
  form.set('cbi.submit', '1');
  form.set('token', props.token);
  form.set('tk_binding_action', 'delete');
  form.set('tk_row_snapshot', JSON.stringify(row));
  await applyBinding(form);
}

async function applyBinding(form: FormData) {
  if (submitting.value || !props.applyEndpoint || !props.confirmEndpoint) return;
  submitting.value = true;
  saveFailed.value = false;
  saveMessage.value = '正在保存并应用…';
  let applied = false;
  try {
    const staged = await fetch(props.manageBindings, {
      method: 'POST', body: form, headers: { 'X-Requested-With': 'XMLHttpRequest' },
      signal: AbortSignal.timeout(15000),
    });
    const cbiState = staged.headers.get('X-CBI-State');
    if (!staged.ok || staged.redirected || (cbiState !== '1' && cbiState !== '2')) throw new Error('Binding rejected');
    const applyResponse = await fetch(props.applyEndpoint + '?' + new URLSearchParams({ token: props.token }), {
      method: 'POST', signal: AbortSignal.timeout(15000),
    });
    if (!applyResponse.ok) throw new Error('Apply rejected');
    applied = true;
    const reply: { token?: unknown } = await applyResponse.json();
    if (typeof reply.token !== 'string' || !reply.token) throw new Error('No rollback confirmation token');
    let confirmed = false;
    for (let attempt = 0; attempt < 12; attempt++) {
      try {
        const response = await fetch(props.confirmEndpoint + '?' + new URLSearchParams({ token: reply.token }), {
          method: 'POST', signal: AbortSignal.timeout(2500),
        });
        if (response.status === 204) { confirmed = true; break; }
      } catch {
        // A short disconnect during apply can recover before the rollback window expires.
      }
      await new Promise(resolve => setTimeout(resolve, 1000));
    }
    if (!confirmed) throw new Error('Apply not confirmed');
    original.value = null;
    creating.value = false;
    relayEdit.value = null;
    relayOriginal.value = null;
    saveMessage.value = '已保存并应用';
    await readBindings();
  } catch {
    saveFailed.value = true;
    saveMessage.value = applied ? '应用尚未确认，路由器会按回滚规则处理。请刷新查看。'
      : '未能保存或应用。请在原设备绑定页检查待应用改动后重试。';
  } finally {
    submitting.value = false;
  }
}

function editBinding(row: BindingEntry) {
  if (submitting.value) return;
  saveMessage.value = '';
  creating.value = false;
  original.value = { ...row };
  edit.value = { name: row.name, mac: row.mac, mac2: row.mac2, node: row.node };
}

const fieldPrefix = computed(() => original.value ? `cbid.passwall_smart.${original.value.id}.` : 'tk_binding_');
const nodeChoices = computed(() => bindings.value?.nodes ?? []);
const repeatedLabels = computed(() => {
  const counts = new Map<string, number>();
  for (const node of nodeChoices.value) counts.set(node.label, (counts.get(node.label) ?? 0) + 1);
  return counts;
});
const nodeLabels = computed(() => new Map(nodeChoices.value.map(node => [node.id, node.label])));
const macPattern = '(?:[0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}';
const visibleBindings = computed(() => {
  const text = query.value.trim().toLowerCase();
  return bindings.value?.entries.filter(row =>
    [row.name, row.mac, row.mac2, row.node, nodeLabels.value.get(row.node) ?? ''].some(value => value.toLowerCase().includes(text))
  ) ?? [];
});
let bindingRequest: AbortController | undefined;

async function readBindings() {
  if (bindingLoading.value || !props.bindingsEndpoint) return;
  bindingLoading.value = true;
  bindingRequest = new AbortController();
  const timeout = setTimeout(() => bindingRequest?.abort(), 3500);
  try {
    const response = await fetch(props.bindingsEndpoint, {
      cache: 'no-store',
      signal: bindingRequest.signal,
    });
    if (!response.ok) throw new Error('Binding configuration unavailable');
    const summary: BindingSummary = await response.json();
    if (![summary.rules, summary.boundRules, summary.devices, summary.duplicateMacs, summary.invalidMacFields]
      .every(value => Number.isInteger(value) && value >= 0)) {
      throw new Error('Invalid binding summary');
    }
    if (!Array.isArray(summary.entries) || !summary.entries.every(row =>
      row && [row.id, row.name, row.mac, row.mac2, row.node].every(value => typeof value === 'string')
    )) throw new Error('Invalid binding entries');
    if (!Array.isArray(summary.nodes) || !summary.nodes.every(node =>
      node && typeof node.id === 'string' && typeof node.label === 'string'
    )) summary.nodes = null;
    if (!Array.isArray(summary.nodeInventory) || !summary.nodeInventory.every(node =>
      node && typeof node.id === 'string' && typeof node.label === 'string'
      && typeof node.protocol === 'string' && typeof node.selectable === 'boolean'
    )) summary.nodeInventory = null;
    if (summary.relay && (typeof summary.relay.enabled !== 'boolean' ||
      typeof summary.relay.autoSwitch !== 'boolean' || typeof summary.relay.node !== 'string')) {
      delete summary.relay;
    }
    bindings.value = summary;
  } catch {
    bindings.value = null;
  } finally {
    clearTimeout(timeout);
    bindingLoading.value = false;
  }
}

onMounted(() => {
  void readBindings();
  if (props.events && typeof EventSource !== 'undefined') {
    stream = new EventSource(props.events);
    stream.addEventListener('status', (event: MessageEvent<string>) => {
      try {
        if (showStatus(JSON.parse(event.data))) lastEventAt = Date.now();
      } catch {
        // The snapshot remains available if the event cannot be parsed.
      }
    });
    stream.addEventListener('unavailable', () => {
      lastEventAt = Date.now();
      budget.value = null;
    detection.value = null;
    memoryProtection.value = null;
    runtime.value = null;
    traffic.value = null;
      state.value = 'offline';
    });
  }
  void refresh();
});
onUnmounted(() => {
  active = false;
  stream?.close();
  bindingRequest?.abort();
  clearTimeout(timer);
  request?.abort();
});
</script>

<template>
  <main class="dashboard">
    <h1>系统运行状态</h1>
    <section class="status-card" aria-live="polite">
      <p :class="state">{{ state === 'online' ? '状态服务已连接' : state === 'loading' ? '正在读取状态' : '状态服务暂不可用' }}</p>
      <dl>
        <dt>代理并发预算</dt>
        <dd>{{ budget === null ? '—' : budget + ' 路' }}</dd>
        <dt v-if="detection !== null">检测并发预算</dt>
        <dd v-if="detection !== null">{{ detection }} 路</dd>
      </dl>
      <p v-if="typeof runtime?.guardDrops === 'number'">防直连拦截 {{ runtime.guardDrops }} 个数据包</p>
      <p v-if="memoryProtection" class="offline">内存使用超过 90%，已启用内存保护</p>
    </section>
    <section v-if="traffic" class="status-card" aria-labelledby="traffic-title">
      <header class="card-header"><h2 id="traffic-title">WAN 流量</h2></header>
      <div class="traffic-metrics">
        <div><span>下载</span><strong>{{ formatRate(traffic.downloadPerSecond) }}</strong></div>
        <div><span>上传</span><strong>{{ formatRate(traffic.uploadPerSecond) }}</strong></div>
        <div><span>本次计数累计下载</span><strong>{{ formatBytes(traffic.downloadBytes) }}</strong></div>
        <div><span>本次计数累计上传</span><strong>{{ formatBytes(traffic.uploadBytes) }}</strong></div>
      </div>
    </section>
    <section v-if="bindingsEndpoint" class="status-card" aria-labelledby="binding-title">
      <header class="card-header">
        <h2 id="binding-title">设备绑定配置</h2>
        <button type="button" :disabled="bindingLoading" @click="readBindings">刷新</button>
      </header>
      <p v-if="bindingLoading" role="status">正在检查配置</p>
      <template v-else-if="bindings">
        <p>{{ bindings.boundRules }} / {{ bindings.rules }} 条规则已填写有效 MAC，共 {{ bindings.devices }} 台设备</p>
        <div class="binding-controls">
          <label>搜索绑定 <input v-model="query" type="search" placeholder="名称、MAC 或节点" /></label>
                    <button v-if="token && manageBindings" type="button" :disabled="submitting" @click="newBinding">添加绑定</button>
          <button v-if="token && bindings.relay" type="button" :disabled="submitting" @click="openRelay">中转设置</button>
          <a v-if="manageBindings" :href="manageBindings">打开原设备绑定</a>
        </div>
        <form v-if="relayEdit" class="binding-editor" @submit.prevent="saveRelay">
          <h3>统一前置中转</h3>
          <label><input v-model="relayEdit.enabled" type="checkbox"> 启用 S5 保护模式</label>
          <label>前置节点
            <select v-model="relayEdit.node" aria-label="前置节点">
              <option value="">未选择</option>
              <option v-if="relayOriginal?.node && !relayOptions.some(item => item.id === relayOriginal?.node)" :value="relayOriginal.node">
                当前节点不可用（保留原设置）
              </option>
              <option v-for="item in relayOptions" :key="item.id" :value="item.id">{{ item.label }} · {{ item.id }}</option>
            </select>
          </label>
          <label><input v-model="relayEdit.autoSwitch" type="checkbox" :disabled="!relayEdit.enabled || !relayEdit.node"> 启用故障自动切换</label>
          <div class="binding-editor-actions">
            <button type="submit" :disabled="submitting">保存中转设置</button>
            <button type="button" :disabled="submitting" @click="relayEdit = null">取消</button>
          </div>
        </form>
        <div v-if="visibleBindings.length" class="binding-table">
          <table>
            <thead><tr><th>名称</th><th>MAC 地址</th><th>MAC 地址 2</th><th>代理节点</th><th v-if="token" scope="col">操作</th></tr></thead>
            <tbody>
              <tr v-for="(row,index) in visibleBindings" :key="row.id">
                <td>{{ row.name || '未命名' }}</td>
                <td>{{ row.mac || '—' }}<small v-if="row.mac">{{ deviceStatus(row.mac, row.node) }}</small></td>
                <td>{{ row.mac2 || '—' }}<small v-if="row.mac2">{{ deviceStatus(row.mac2, row.node) }}</small></td>
                <td>{{ nodeLabels.get(row.node) || row.node || '未选择' }}</td>
                                <td v-if="token">
                  <button type="button" :disabled="submitting" @click="editBinding(row)">编辑</button>
                  <button type="button" :disabled="submitting || !!query.trim() || index===0" aria-label="上移绑定" @click="moveBinding(row,-1)">↑</button>
                  <button type="button" :disabled="submitting || !!query.trim() || index===visibleBindings.length-1" aria-label="下移绑定" @click="moveBinding(row,1)">↓</button>
                  <button type="button" :disabled="submitting" @click="removeBinding(row)">删除</button>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
        <form v-if="(original || creating) && token && manageBindings" class="binding-editor" :action="manageBindings" method="post" @submit.prevent="saveBinding">
          <h3>{{ creating ? '添加绑定' : '编辑绑定' }}</h3>
          <input type="hidden" name="token" :value="token">
          <input type="hidden" name="cbi.submit" value="1">
          <input type="hidden" name="cbi.sts.passwall_smart.binding" value="">
          <input v-if="creating" type="hidden" name="tk_binding_action" value="create">
          <input v-else type="hidden" :name="fieldPrefix + '_save_row'" value="1">
          <label v-if="bindings?.nodes">代理节点
            <select aria-label="代理节点" v-model="edit.node" :name="fieldPrefix + 'node'">
              <option value="">未选择（该设备断网）</option>
              <option v-if="original?.node && !nodeLabels.has(original.node)" :value="original.node">
                当前节点不可用（保留原设置）
              </option>
              <option v-for="item in nodeChoices" :key="item.id" :value="item.id" :title="item.id">
                {{ item.label }}{{ (repeatedLabels.get(item.label) ?? 0) > 1 ? ' · ' + item.id : '' }}
              </option>
            </select>
          </label>
          <input v-else type="hidden" :name="fieldPrefix + 'node'" :value="original?.node ?? ''">
          <input v-if="original" type="hidden" name="tk_row_snapshot" :value="JSON.stringify(original)">
          <label>名称 <input v-model="edit.name" :name="fieldPrefix + 'name'" maxlength="255"></label>
          <label>MAC 地址 <input v-model="edit.mac" :name="fieldPrefix + 'mac'" :pattern="macPattern" maxlength="17" placeholder="可留空"></label>
          <label>MAC 地址 2 <input v-model="edit.mac2" :name="fieldPrefix + 'mac2'" :pattern="macPattern" maxlength="17" placeholder="可留空"></label>
          <div class="binding-editor-actions">
            <button type="submit" :disabled="submitting">保存并应用</button>
            <button type="button" :disabled="submitting" @click="original = null; creating = false">取消</button>
          </div>
        </form>
        <p v-if="saveMessage" :class="{offline: saveFailed}" role="status">{{ saveMessage }}</p>
        <p v-if="!visibleBindings.length">{{ query ? '没有匹配的设备' : '暂无绑定规则' }}</p>
        <p v-if="bindings.duplicateMacs || bindings.invalidMacFields" class="offline" role="status">
          重复 MAC {{ bindings.duplicateMacs }} 个，无效 MAC 字段 {{ bindings.invalidMacFields }} 项
        </p>
      </template>
      <p v-else class="offline" role="status">暂时无法读取绑定配置</p>
    </section>
    <NodeManager v-if="bindingsEndpoint"
      :nodes="bindings?.nodeInventory ?? null" :token="token"
      :node-page="nodePage" :node-edit="nodeEdit" :node-mutation="nodeMutation" :node-import="nodeImport" :socks-import="socksImport"
      @reload="readBindings" />
  </main>
</template>

<style>
.tk-dashboard-page {margin: 0; background: #121821;}
.dashboard-back {display: inline-block; margin: 20px 20px 0; color: #a4dff7; font: 14px system-ui, sans-serif;}
.dashboard {max-width: 880px; margin: 0 auto; padding: 32px 20px; color: #e7eef8; font: 16px system-ui, sans-serif;}
.dashboard h1 {font-size: 26px;}
.status-card {padding: 18px 24px; border: 1px solid #334256; border-radius: 12px; background: #192230;}
.status-card + .status-card {margin-top: 14px;}
.card-header {display: flex; justify-content: space-between; align-items: center;}
.card-header h2 {font-size: 18px;}
.status-card button {padding: 6px 12px; color: inherit; background: #23384c; border: 1px solid #405774; border-radius: 6px;}
.status-card dl {margin: 20px 0 0;}
.status-card dt {color: #c3d0e2;}
.status-card dd {margin: 6px 0 0; font-size: 32px; font-weight: 700;}
.status-card .online {color: #7fe4bc;}
.status-card .offline {color: #ffabb1;}
.binding-controls {display:flex; flex-wrap:wrap; align-items:center; justify-content:space-between; gap:12px; margin:16px 0;}
.binding-controls input {background:#111a27;color:inherit;border:1px solid #405774;border-radius:6px;padding:7px;}
.binding-controls a {color:#a4dff7;}
.binding-table {overflow-x:auto;}
.binding-table table {width:100%;border-collapse:collapse;}
.binding-table th,.binding-table td {padding:8px 10px;text-align:left;border-bottom:1px solid #334256;white-space:nowrap;}
.binding-editor {display:grid;gap:10px;margin-top:18px;}
.binding-editor label {display:grid;gap:4px;max-width:340px;}
.binding-editor input,.binding-editor select {padding:7px;background:#111a27;border:1px solid #405774;border-radius:6px;color:inherit;}
.binding-editor-actions {display:flex;gap:8px;}
.binding-table small {display:block;color:#afbdd0;margin-top:3px;}
.traffic-metrics {display:flex;flex-wrap:wrap;gap:12px 24px;}
.traffic-metrics div {min-width:120px;display:grid;gap:5px;}
.traffic-metrics span {color:#c3d0e2;font-size:14px;}
</style>
