import { create } from 'zustand';

interface NavigationState {
  currentPath: string;
  routeState: Record<string, any> | null;
  navigate: (path: string, state?: Record<string, any> | null) => void;
}

export const useNavigationStore = create<NavigationState>((set) => ({
  currentPath: typeof window !== 'undefined' ? (window.location.pathname || '/') : '/',
  routeState: null,
  navigate: (path, state = null) => {
    set({ currentPath: path, routeState: state });
    if (typeof window !== 'undefined') {
      window.history.pushState(state, '', path);
    }
  },
}));

if (typeof window !== 'undefined') {
  window.addEventListener('popstate', (event) => {
    useNavigationStore.setState({
      currentPath: (window.location.pathname || '/') + window.location.search,
      routeState: (event.state as Record<string, any>) || null,
    });
  });
}
