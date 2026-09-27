import { create } from 'zustand';

interface NavigationState {
  currentPath: string;
  navigate: (path: string) => void;
}

export const useNavigationStore = create<NavigationState>((set) => ({
  currentPath: typeof window !== 'undefined' ? (window.location.pathname || '/') : '/',
  navigate: (path) => {
    set({ currentPath: path });
    if (typeof window !== 'undefined') {
      window.history.pushState(null, '', path);
    }
  },
}));

if (typeof window !== 'undefined') {
  window.addEventListener('popstate', () => {
    useNavigationStore.setState({ 
      currentPath: (window.location.pathname || '/') + window.location.search 
    });
  });
}
