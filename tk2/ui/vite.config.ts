import vue from '@vitejs/plugin-vue';
import { defineConfig } from 'vite';
export default defineConfig({
  define: { 'process.env.NODE_ENV': JSON.stringify('production') },
  plugins: [vue()],
  build: {
    lib: { entry: 'main.ts', formats: ['es'], fileName: () => 'dashboard.js', cssFileName: 'dashboard' },
    outDir: 'dist'
  }
});
