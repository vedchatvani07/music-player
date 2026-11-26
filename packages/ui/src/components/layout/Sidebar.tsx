'use client';

import React, { useEffect, useState } from 'react';
import Link from '../../shims/link';
import { usePathname, useRouter } from '../../shims/navigation';
import { Home, Compass, Radio, Library, Clock, LogOut, BarChart3, PanelLeftClose, PanelLeftOpen } from 'lucide-react';
import { cn } from '../../lib/utils';
import { useAuthStore } from '../../store/useAuthStore';
import { useUIStore } from '../../store/useUIStore';
import { motion } from 'framer-motion';

export function Sidebar() {
  const { user, logout } = useAuthStore();
  const { isSidebarCollapsed, toggleSidebar, setSidebarCollapsed, pinnedItems } = useUIStore();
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

  const rawName = (user?.username || user?.name || 'User').replace(/^@/, '');
  const displayHandle = rawName;
  const initial = rawName.charAt(0).toUpperCase() || 'U';

  const [avatarError, setAvatarError] = useState(false);
  useEffect(() => {
    setAvatarError(false);
  }, [user?.avatarUrl]);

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
          <div className="w-8 h-8 rounded-full flex items-center justify-center shrink-0 overflow-hidden border border-white/10 bg-white/5 shadow-md">
            <img src="/logo.png" alt="MELØ" className="w-full h-full object-contain" />
          </div>
          {!isSidebarCollapsed && (
            <div className="overflow-hidden">
              <h1 className="font-heading text-xl font-black text-white tracking-tight">MELØ</h1>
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
          <NavLink href="/radio" icon={Radio} isActive={pathname.startsWith('/radio')} isCollapsed={isSidebarCollapsed}>Radio</NavLink>
        </div>

        <div className="space-y-1">
          {!isSidebarCollapsed && (
            <p className="px-3 text-[11px] font-bold text-white uppercase tracking-wider mb-2">Your Library</p>
          )}
          <NavLink href="/library" icon={Library} isActive={pathname.startsWith('/library')} isCollapsed={isSidebarCollapsed}>Your Library</NavLink>
          <NavLink href="/history" icon={Clock} isActive={pathname.startsWith('/history')} isCollapsed={isSidebarCollapsed}>Recently Played</NavLink>
          {user && (
            <NavLink href="/stats" icon={BarChart3} isActive={pathname.startsWith('/stats')} isCollapsed={isSidebarCollapsed}>Stats & Wrapped</NavLink>
          )}
        </div>

        {pinnedItems.length > 0 && (
          <div className="space-y-1.5 pt-2 border-t border-white/5">
            {!isSidebarCollapsed && (
              <div className="flex items-center justify-between px-3 mb-2">
                <p className="text-[10px] font-bold uppercase tracking-wider text-muted-foreground/60">
                  Pinned
                </p>
                <span className="text-[10px] font-mono text-zinc-500">{pinnedItems.length}/6</span>
              </div>
            )}
            <nav className="space-y-1">
              {pinnedItems.map((item) => {
                const isActive = pathname === item.href;
                return (
                  <Link
                    key={item.id}
                    href={item.href}
                    title={isSidebarCollapsed ? `${item.title} (${item.subtitle || item.type})` : undefined}
                    className={`group flex items-center justify-between text-xs font-medium rounded-xl transition-colors ${
                      isSidebarCollapsed ? 'justify-center px-0 py-2' : 'px-3 py-2'
                    } ${
                      isActive
                        ? 'bg-white/10 text-white'
                        : 'text-zinc-400 hover:text-white hover:bg-white/[0.04]'
                    }`}
                  >
                    <div className="flex items-center gap-2.5 min-w-0">
                      {item.art ? (
                        <img
                          src={item.art}
                          alt={item.title}
                          referrerPolicy="no-referrer"
                          className={`w-7 h-7 object-cover shrink-0 border border-white/10 ${
                            item.type === 'artist' ? 'rounded-full' : 'rounded-lg'
                          }`}
                        />
                      ) : (
                        <div className="w-7 h-7 rounded-lg bg-primary/20 border border-primary/40 flex items-center justify-center text-[10px] font-bold text-primary shrink-0">
                          {item.title.slice(0, 1).toUpperCase()}
                        </div>
                      )}
                      {!isSidebarCollapsed && (
                        <div className="min-w-0 flex-1 text-left">
                          <p className="text-xs font-semibold text-zinc-200 truncate">{item.title}</p>
                          <p className="text-[10px] text-zinc-500 capitalize truncate">
                            {item.subtitle || item.type}
                          </p>
                        </div>
                      )}
                    </div>
                  </Link>
                );
              })}
            </nav>
          </div>
        )}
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
            {user.avatarUrl && !avatarError ? (
              <img
                src={user.avatarUrl}
                alt={displayHandle}
                referrerPolicy="no-referrer"
                crossOrigin="anonymous"
                loading="eager"
                onError={() => setAvatarError(true)}
                className="w-8 h-8 rounded-full object-cover border border-white/20 shrink-0 shadow-md"
              />
            ) : (
              <div className="w-8 h-8 rounded-full bg-zinc-800 border border-white/20 flex items-center justify-center text-white font-bold text-xs flex-shrink-0 shadow-sm">
                {initial}
              </div>
            )}
            {!isSidebarCollapsed && (
              <div className="overflow-hidden min-w-0">
                <p className="text-xs font-bold text-white truncate">
                  {displayHandle}
                </p>
                <p className="text-[10px] text-zinc-400 truncate mt-0.5 font-normal">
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
      ) : null}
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
          className="absolute inset-0 rounded-xl bg-white/10 border border-white/15"
          transition={{
            type: 'spring',
            stiffness: 420,
            damping: 34,
            mass: 0.5,
          }}
        />
      )}
      <Icon className={cn("w-5 h-5 relative z-10 shrink-0 transition-colors", isActive ? "text-white" : "text-white/70 group-hover:text-white")} />
      {!isCollapsed && <span className="relative z-10 text-white font-medium truncate">{children}</span>}
    </Link>
  );
}
