import React, { useState } from 'react';
import {
  Activity,
  BarChart3,
  Bot,
  ChevronLeft,
  ChevronRight,
  Cpu,
  DollarSign,
  FileSearch,
  KeyRound,
  LayoutDashboard,
  LogOut,
  Menu,
  Mic,
  Moon,
  Settings,
  ShieldCheck,
  Sun,
  Users,
  type LucideIcon,
} from 'lucide-react';
import { useAuth } from '../context/AuthContext';
import type { NavSection } from '../types/admin';

const NAV_ITEMS: Array<{ id: NavSection; label: string; icon: LucideIcon }> = [
  { id: 'overview', label: 'Command Center', icon: LayoutDashboard },
  { id: 'users', label: 'User Management', icon: Users },
  { id: 'admins', label: 'Administrator Management', icon: ShieldCheck },
  { id: 'providers', label: 'API Providers', icon: KeyRound },
  { id: 'usage', label: 'API Usage Analytics', icon: BarChart3 },
  { id: 'costs', label: 'Cost Analytics', icon: DollarSign },
  { id: 'models', label: 'AI Model Management', icon: Cpu },
  { id: 'voice', label: 'Voice Analytics', icon: Mic },
  { id: 'search', label: 'Web Search Analytics', icon: FileSearch },
  { id: 'sessions', label: 'Session Management', icon: Bot },
  { id: 'system', label: 'System Monitoring', icon: Activity },
  { id: 'audit', label: 'Audit Logs', icon: ShieldCheck },
  { id: 'settings', label: 'Settings', icon: Settings },
];

export const AdminLayout: React.FC<{
  active: NavSection;
  onSelect: (s: NavSection) => void;
  days: number;
  onDaysChange: (d: number) => void;
  dark: boolean;
  onToggleDark: () => void;
  children: React.ReactNode;
}> = ({ active, onSelect, days, onDaysChange, dark, onToggleDark, children }) => {
  const { admin, logout } = useAuth();
  const [collapsed, setCollapsed] = useState(false);
  const [mobileOpen, setMobileOpen] = useState(false);

  const currentLabel = NAV_ITEMS.find((n) => n.id === active)?.label || 'Command Center';

  return (
    <div className="admin-shell">
      <aside className={`sidebar ${collapsed ? 'collapsed' : ''} ${mobileOpen ? 'mobile-open' : ''}`}>
        <div className="sidebar-brand">
          <img src="/admin/assets/calio_icon_dark.png" alt="CALIO" />
          <div className="sidebar-brand-text">
            <span className="sidebar-brand-title">CALIO ADMIN</span>
            <span className="sidebar-brand-sub">Command Center</span>
          </div>
        </div>

        <nav className="sidebar-nav" aria-label="Primary Navigation">
          {NAV_ITEMS.map((item) => {
            const Icon = item.icon;
            return (
              <button
                key={item.id}
                type="button"
                className={`nav-item ${active === item.id ? 'active' : ''}`}
                onClick={() => {
                  onSelect(item.id);
                  setMobileOpen(false);
                }}
              >
                <Icon size={17} />
                <span className="nav-label">{item.label}</span>
              </button>
            );
          })}
        </nav>

        <div className="sidebar-footer">
          <span className="sidebar-footer-text">by</span>
          <img src="/admin/assets/caldim_logo.png" alt="CALDIM" />
        </div>
      </aside>

      <div className="main-area">
        <header className="topbar">
          <div className="topbar-left">
            <button
              type="button"
              className="btn btn-sm mobile-menu-btn"
              onClick={() => setMobileOpen(!mobileOpen)}
              aria-label="Toggle Menu"
            >
              <Menu size={16} />
            </button>
            <button
              type="button"
              className="btn btn-sm desktop-collapse-btn"
              onClick={() => setCollapsed(!collapsed)}
              aria-label="Collapse Sidebar"
            >
              {collapsed ? <ChevronRight size={16} /> : <ChevronLeft size={16} />}
            </button>
            <h1 className="topbar-title">{currentLabel}</h1>
          </div>

          <div className="topbar-right">
            <select
              className="select"
              aria-label="Date Range"
              value={days}
              onChange={(e) => onDaysChange(Number(e.target.value))}
            >
              <option value={1}>Last 24 hours</option>
              <option value={7}>Last 7 days</option>
              <option value={30}>Last 30 days</option>
              <option value={90}>Last 90 days</option>
            </select>
            <button type="button" className="btn btn-sm" onClick={onToggleDark} aria-label="Toggle Theme">
              {dark ? <Sun size={15} /> : <Moon size={15} />}
            </button>
            <span className="badge badge-neutral">{admin?.name} ({admin?.role})</span>
            <button type="button" className="btn btn-sm" onClick={() => void logout()}>
              <LogOut size={14} /> Logout
            </button>
          </div>
        </header>

        <main className="content">{children}</main>
      </div>
    </div>
  );
};
