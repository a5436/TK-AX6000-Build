import { createApp } from 'vue';
import Dashboard from './Dashboard.vue';

const root = document.getElementById('tk-dashboard');
if (root) createApp(Dashboard, { endpoint: root.dataset.endpoint ?? '', events: root.dataset.events ?? '', bindingsEndpoint: root.dataset.bindings ?? '' }).mount(root);
