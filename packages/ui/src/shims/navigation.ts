import { useNavigationStore } from '../store/useNavigationStore';

export function useRouter() {
  const navigate = useNavigationStore((s) => s.navigate);
  return {
    push: (path: string) => navigate(path),
    replace: (path: string) => navigate(path),
    prefetch: () => {},
    back: () => {
      if (typeof window !== 'undefined') {
        window.history.back();
      }
    },
    forward: () => {
      if (typeof window !== 'undefined') {
        window.history.forward();
      }
    },
  };
}

export function usePathname() {
  const currentPath = useNavigationStore((s) => s.currentPath);
  return currentPath.split('?')[0] || '/';
}

export function useParams() {
  const currentPath = useNavigationStore((s) => s.currentPath);
  const cleanPath = currentPath.split('?')[0];
  const parts = cleanPath.split('/').filter(Boolean);
  if (parts.length >= 2) {
    try {
      const decoded = decodeURIComponent(parts[1]);
      return { id: decoded, name: decoded };
    } catch {
      return { id: parts[1], name: parts[1] };
    }
  }
  return {};
}

export function useSearchParams() {
  const currentPath = useNavigationStore((s) => s.currentPath);
  const qIndex = currentPath.indexOf('?');
  const search = qIndex !== -1 ? currentPath.slice(qIndex) : '';
  return new URLSearchParams(search);
}
