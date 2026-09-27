'use client';

import React, { useEffect } from 'react';
import Link from '../../shims/link';
import { usePathname, useRouter } from '../../shims/navigation';
import { Home, Compass, Library, Clock, LogOut, BarChart3, PanelLeftClose, PanelLeftOpen } from 'lucide-react';
import { cn } from '../../lib/utils';
import { useAuthStore } from '../../store/useAuthStore';
import { useUIStore } from '../../store/useUIStore';
import { motion } from 'framer-motion';

export function Sidebar() {
  const { user, logout } = useAuthStore();
  const { isSidebarCollapsed, toggleSidebar, setSidebarCollapsed } = useUIStore();
  const router = useRouter();
  const pathname = usePathname();

  useEffect(() => {
    const handleResize = () => {
      if (typeof window !== 'undefined' && window.innerWidth < 1024) {
        setSidebarCollapsed(true);
      }
    };
    handleResize();
    window.addEventListener('resize', handleResize);
    return () => window.removeEventListener('resize', handleResize);
  }, [setSidebarCollapsed]);

  const handleLogout = () => {
    logout();
    router.push('/login');
  };

  const rawName = user?.username || user?.name || 'User';
  const displayHandle = user?.username 
    ? (user.username.startsWith('@') ? user.username : `@${user.username}`)
    : (user?.name || 'User');
  const initial = rawName.replace(/^@/, '').charAt(0).toUpperCase() || 'U';

  return (
    <aside
      className={cn(
        "bg-zinc-950/60 border-r border-white/10 h-full flex flex-col pt-6 z-20 select-none transform-gpu will-change-transform transition-[width] duration-300 shrink-0",
        isSidebarCollapsed ? "w-16" : "w-60 lg:w-64"
      )}
      style={{
        WebkitBackdropFilter: 'blur(28px) saturate(135%)',
        backdropFilter: 'blur(28px) saturate(135%)',
      }}
    >
      <div className={cn(
        "mb-8 flex items-center transition-all",
        isSidebarCollapsed ? "px-2.5 justify-center flex-col gap-3" : "px-5 justify-between gap-3"
      )}>
        <div className="flex items-center gap-3 overflow-hidden cursor-pointer" onClick={toggleSidebar}>
          <div className="w-8 h-8 rounded-full flex items-center justify-center shrink-0 overflow-hidden shadow-lg shadow-amber-500/25">
            <img src="/logo.png" alt="MELØ" className="w-full h-full object-contain" />
          </div>
          {!isSidebarCollapsed && (
            <div className="overflow-hidden">
              <h1 className="text-xl font-bold bg-clip-text text-transparent bg-gradient-to-r from-white via-amber-100 to-white/60 tracking-tight">MELØ</h1>
              <p className="text-[10px] text-zinc-500 uppercase tracking-widest mt-0.5 ml-0.5">Listen differently.</p>
            </div>
          )}
        </div>

        <button
          onClick={toggleSidebar}
          title={isSidebarCollapsed ? "Expand Sidebar" : "Collapse Sidebar"}
          className="p-1.5 rounded-lg text-zinc-400 hover:text-white hover:bg-white/10 transition-colors cursor-pointer"
        >
          {isSidebarCollapsed ? (
            <PanelLeftOpen className="w-4 h-4" />
          ) : (
            <PanelLeftClose className="w-4 h-4" />
          )}
        </button>
      </div>

      <nav className="flex-1 px-2 space-y-7 overflow-y-auto">
        <div className="space-y-1">
          {!isSidebarCollapsed && (
            <p className="px-3 text-[11px] font-bold text-white uppercase tracking-wider mb-2">Discover</p>
          )}
          <NavLink href="/" icon={Home} isActive={pathname === '/'} isCollapsed={isSidebarCollapsed}>Home</NavLink>
          <NavLink href="/search" icon={Compass} isActive={pathname.startsWith('/search')} isCollapsed={isSidebarCollapsed}>Discover</NavLink>
        </div>

        <div className="space-y-1">
          {!isSidebarCollapsed && (
            <p className="px-3 text-[11px] font-bold text-white uppercase tracking-wider mb-2">Your Library</p>
          )}
          <NavLink href="/library" icon={Library} isActive={pathname.startsWith('/library')} isCollapsed={isSidebarCollapsed}>Your Library</NavLink>
          <NavLink href="/history" icon={Clock} isActive={pathname.startsWith('/history')} isCollapsed={isSidebarCollapsed}>Recently Played</NavLink>
          {user && user.id !== 'guest' && (
            <NavLink href="/stats" icon={BarChart3} isActive={pathname.startsWith('/stats')} isCollapsed={isSidebarCollapsed}>Stats & Wrapped</NavLink>
          )}
        </div>
      </nav>

      {/* User Info & Quick Logout Footer with Liquid Glass finish */}
      {user && user.id !== 'guest' ? (
        <div className={cn(
          "mb-2.5 rounded-2xl liquid-glass-card flex items-center border border-white/12 transition-all",
          isSidebarCollapsed 
            ? "mx-2 p-2 justify-center h-12" 
            : "mx-2.5 p-3 justify-between gap-2.5 h-[76px]"
        )}>
          <div className="flex items-center gap-2.5 overflow-hidden min-w-0" title={displayHandle}>
            {user.avatarUrl ? (
              <img src={user.avatarUrl} alt={displayHandle} className="w-8 h-8 rounded-full object-cover border border-primary/50 shrink-0 shadow-md" />
            ) : (
              <div className="w-8 h-8 rounded-full bg-gradient-to-br from-primary to-accent border border-primary/50 flex items-center justify-center text-zinc-950 font-bold text-xs flex-shrink-0 shadow-md">
                {initial}
              </div>
            )}
            {!isSidebarCollapsed && (
              <div className="overflow-hidden min-w-0">
                <p className="text-xs font-bold text-white truncate drop-shadow-sm">
                  {displayHandle}
                </p>
                <p className="text-[10px] text-white/90 truncate mt-0.5 font-normal">
                  {user.email}
                </p>
              </div>
            )}
          </div>

          {!isSidebarCollapsed && (
            <button
              onClick={handleLogout}
              title="Log Out"
              className="p-1.5 rounded-lg text-white/80 hover:text-red-400 hover:bg-red-500/10 transition-colors flex-shrink-0 active:scale-95 cursor-pointer"
            >
              <LogOut className="w-4 h-4" />
            </button>
          )}
        </div>
      ) : (
        <div className={cn("mb-2.5 transition-all", isSidebarCollapsed ? "p-1 mx-2" : "p-2 mx-2.5")}>
          <Link
            href="/login"
            title="Sign in with Google"
            className={cn(
              "w-full rounded-2xl bg-white hover:bg-zinc-100 text-zinc-950 font-semibold text-xs flex items-center justify-center gap-2 shadow-lg transition-all active:scale-95 cursor-pointer",
              isSidebarCollapsed ? "py-2.5 px-0" : "py-2.5 px-3"
            )}
          >
            <svg className="w-4 h-4 shrink-0" viewBox="0 0 24 24">
              <path fill="#4285F4" d="M22.56 12.25c0-.78-.07-1.53-.2-2.25H12v4.26h5.92c-.26 1.37-1.04 2.53-2.21 3.31v2.77h3.57c2.08-1.92 3.28-4.74 3.28-8.09z" />
              <path fill="#34A853" d="M12 23c2.97 0 5.46-.98 7.28-2.66l-3.57-2.77c-.98.66-2.23 1.06-3.71 1.06-2.86 0-5.29-1.93-6.16-4.53H2.18v2.84C3.99 20.53 7.7 23 12 23z" />
              <path fill="#FBBC05" d="M5.84 14.09c-.22-.66-.35-1.36-.35-2.09s.13-1.43.35-2.09V7.06H2.18C1.43 8.55 1 10.22 1 12s.43 3.45 1.18 4.94l2.85-2.22.81-.63z" />
              <path fill="#EA4335" d="M12 5.38c1.62 0 3.06.56 4.21 1.64l3.15-3.15C17.45 2.09 14.97 1 12 1 7.7 1 3.99 3.47 2.18 7.06l3.66 2.84c.87-2.6 3.3-4.52 6.16-4.52z" />
            </svg>
            {!isSidebarCollapsed && <span>Sign In with Google</span>}
          </Link>
        </div>
      )}
    </aside>
  );
}

function NavLink({
  href,
  icon: Icon,
  isActive,
  children,
  isCollapsed,
}: {
  href: string;
  icon: any;
  isActive: boolean;
  children: React.ReactNode;
  isCollapsed?: boolean;
}) {
  return (
    <Link
      href={href}
      title={typeof children === 'string' ? children : undefined}
      className={cn(
        "relative flex items-center gap-3 px-3 py-2.5 rounded-xl text-sm font-medium transition-all duration-200 group active:scale-95 text-white",
        isCollapsed ? "justify-center" : "justify-start",
        isActive ? "text-white" : "text-white/80 hover:text-white"
      )}
    >
      {/* Sliding Liquid Indicator Pill with Framer Motion Spring Dynamics */}
      {isActive && (
        <motion.div
          layoutId="sidebarActivePill"
          className="absolute inset-0 rounded-xl bg-primary/15 border border-primary/30 shadow-[0_0_16px_rgba(245,158,11,0.25)]"
          transition={{
            type: 'spring',
            stiffness: 420,
            damping: 34,
            mass: 0.5,
          }}
        />
      )}
      <Icon className={cn("w-5 h-5 relative z-10 shrink-0 transition-colors", isActive ? "text-primary drop-shadow-[0_0_8px_rgba(245,158,11,0.6)]" : "text-white/80 group-hover:text-white")} />
      {!isCollapsed && <span className="relative z-10 text-white font-medium truncate">{children}</span>}
    </Link>
  );
}
