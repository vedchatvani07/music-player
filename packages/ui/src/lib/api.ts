import axios from 'axios';
import { useAuthStore } from '../store/useAuthStore';

// Lightweight circuit breaker for localhost:3001 when backend is dead in Tauri desktop mode
let localhostDeadUntil = 0;

export function isLocalhostDown(): boolean {
  return Date.now() < localhostDeadUntil;
}

export function markLocalhostDown(cooldownMs = 5 * 60 * 1000) {
  localhostDeadUntil = Date.now() + cooldownMs;
}

// Create an Axios instance
const api = axios.create({
  baseURL: (typeof process !== 'undefined' ? process.env.NEXT_PUBLIC_API_URL : (import.meta as any).env?.VITE_API_URL) || 'http://localhost:3001',
});

// Add a request interceptor to inject the JWT token and guard against dead localhost in desktop
api.interceptors.request.use(
  (config) => {
    const isTauri = typeof window !== 'undefined' && Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);
    const url = config.url || '';
    const baseURL = config.baseURL || '';
    const isLocalhost = baseURL.includes('localhost:3001') || url.includes('localhost:3001') || (!baseURL && url.startsWith('/'));

    if (isTauri && isLocalhost && isLocalhostDown()) {
      return Promise.reject(new axios.Cancel('Localhost:3001 circuit breaker active (backend offline)'));
    }

    const token = useAuthStore.getState().token;
    if (token) {
      config.headers.Authorization = `Bearer ${token}`;
    }
    return config;
  },
  (error) => {
    return Promise.reject(error);
  }
);

// Add a response interceptor to handle retries on network error and 401 errors gracefully
api.interceptors.response.use(
  (response) => response,
  async (error) => {
    if (axios.isCancel(error)) {
      return Promise.reject(error);
    }

    const config = error.config;
    const isTauri = typeof window !== 'undefined' && Boolean((window as any).__TAURI_INTERNALS__ || (window as any).__TAURI__);
    const isNetworkErr = !error.response || error.code === 'ERR_NETWORK' || error.code === 'ECONNREFUSED' || error.message?.includes('Network Error');

    // Trip circuit breaker for dead localhost:3001 in Tauri desktop mode
    if (isTauri && isNetworkErr) {
      const url = config?.url || '';
      const baseURL = config?.baseURL || '';
      if (baseURL.includes('localhost:3001') || url.includes('localhost:3001') || (!baseURL && url.startsWith('/'))) {
        markLocalhostDown();
        return Promise.reject(error);
      }
    }

    // Retry once or twice if network error occurs (e.g. backend is starting up), but skip for search/suggest
    const isSearchOrSuggest = config?.url?.includes('/music/search') || config?.url?.includes('/music/suggest');
    if (!isSearchOrSuggest && isNetworkErr && config && !config._retryCount) {
      config._retryCount = (config._retryCount || 0) + 1;
      if (config._retryCount <= 2) {
        await new Promise((resolve) => setTimeout(resolve, 1000 * config._retryCount));
        return api(config);
      }
    }

    if (error.response && error.response.status === 401) {
      const isAuthEndpoint =
        config?.url?.includes('/auth/login') ||
        config?.url?.includes('/auth/register') ||
        config?.url?.includes('/auth/guest');
      if (!isAuthEndpoint) {
        // In desktop/SPA environments, NEVER trigger window.location.href = '/login'
        // as doing so restarts Vite/WebView2, unmounts React, and kills active audio streams.
        console.warn('[API] 401 received on protected endpoint, keeping app and audio alive');
      }
    }
    return Promise.reject(error);
  }
);

export default api;
