import { createApp } from 'vue';
import Dashboard from './Dashboard.vue';

const root = document.getElementById('tk-dashboard');
if (root) {
  createApp(Dashboard, {
    endpoint: root.dataset.endpoint ?? '',
    events: root.dataset.events ?? '',
    bindingsEndpoint: root.dataset.bindings ?? '',
    manageBindings: root.dataset.manageBindings ?? '',
    token: root.dataset.token ?? '',
    applyEndpoint: root.dataset.apply ?? '',
    confirmEndpoint: root.dataset.confirm ?? '',
    nodePage: root.dataset.nodePage ?? '',
    nodeEdit: root.dataset.nodeEdit ?? '',
    nodeMutation: root.dataset.nodeMutation ?? '',
    nodeImport: root.dataset.nodeImport ?? '',
    socksImport: root.dataset.socksImport ?? '',
  }).mount(root);
}
