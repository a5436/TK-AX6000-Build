<script setup lang="ts">
import { onMounted, onUnmounted, ref } from 'vue';

const props = defineProps<{ endpoint: string; events: string; bindingsEndpoint: string }>();
const budget = ref<number | null>(null);
const state = ref<'loading' | 'online' | 'offline'>('loading');
let timer: ReturnType<typeof setTimeout> | undefined;
let active = true;
let stream: EventSource | undefined;
let lastEventAt = 0;

function showStatus(raw: unknown) {
  const limit = (raw as { deploymentLimit?: unknown } | null)?.deploymentLimit;
  if (typeof limit !== 'number' || !Number.isInteger(limit) || limit < 1) return false;
  budget.value = limit;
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
    state.value = 'offline';
  } finally {
    clearTimeout(timeout);
    if (active) timer = setTimeout(refresh, 5000);
  }
}

type BindingSummary = {
  rules: number;
  boundRules: number;
  devices: number;
  duplicateMacs: number;
  invalidMacFields: number;
};

const bindings = ref<BindingSummary | null>(null);
const bindingLoading = ref(false);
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
      </dl>
    </section>
    <section v-if="bindingsEndpoint" class="status-card" aria-labelledby="binding-title">
      <header class="card-header">
        <h2 id="binding-title">设备绑定配置</h2>
        <button type="button" :disabled="bindingLoading" @click="readBindings">刷新</button>
      </header>
      <p v-if="bindingLoading" role="status">正在检查配置</p>
      <template v-else-if="bindings">
        <p>{{ bindings.boundRules }} / {{ bindings.rules }} 条规则已填写有效 MAC，共 {{ bindings.devices }} 台设备</p>
        <p v-if="bindings.duplicateMacs || bindings.invalidMacFields" class="offline" role="status">
          重复 MAC {{ bindings.duplicateMacs }} 个，无效 MAC 字段 {{ bindings.invalidMacFields }} 项
        </p>
      </template>
      <p v-else class="offline" role="status">暂时无法读取绑定配置</p>
    </section>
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
.card-header button {padding: 6px 12px; color: inherit; background: #23384c; border: 1px solid #405774; border-radius: 6px;}
.status-card dl {margin: 20px 0 0;}
.status-card dt {color: #c3d0e2;}
.status-card dd {margin: 6px 0 0; font-size: 32px; font-weight: 700;}
.status-card .online {color: #7fe4bc;}
.status-card .offline {color: #ffabb1;}
</style>
