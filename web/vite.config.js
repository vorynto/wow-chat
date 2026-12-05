import { defineConfig } from 'vite';
// Relative base so the built app can be hosted at any path (and opened as static files).
export default defineConfig({ base: './', build: { target: 'es2020' } });
