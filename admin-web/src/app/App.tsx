import React, { useEffect, useState } from 'react';
import { AuthProvider, useAuth } from '../context/AuthContext';
import { AdminLayout } from '../layouts/AdminLayout';
import { AdminsPage } from '../pages/Admins/AdminsPage';
import { AuditPage } from '../pages/Audit/AuditPage';
import { CostsPage } from '../pages/Costs/CostsPage';
import { LoginPage } from '../pages/Login/LoginPage';
import { ModelsPage } from '../pages/Models/ModelsPage';
import { OverviewPage } from '../pages/Overview/OverviewPage';
import { ProvidersPage } from '../pages/Providers/ProvidersPage';
import { SearchPage } from '../pages/Search/SearchPage';
import { SessionsPage } from '../pages/Sessions/SessionsPage';
import { SettingsPage } from '../pages/Settings/SettingsPage';
import { SystemPage } from '../pages/System/SystemPage';
import { UsagePage } from '../pages/Usage/UsagePage';
import { UsersPage } from '../pages/Users/UsersPage';
import { VoicePage } from '../pages/Voice/VoicePage';
import type { NavSection } from '../types/admin';

const AdminShell: React.FC = () => {
  const { admin, loading } = useAuth();
  const [section, setSection] = useState<NavSection>('overview');
  const [days, setDays] = useState(30);
  const [dark, setDark] = useState(false);

  useEffect(() => {
    document.documentElement.setAttribute('data-theme', dark ? 'dark' : 'light');
  }, [dark]);

  if (loading) {
    return (
      <div className="empty-state" style={{ paddingTop: 80 }}>
        Verifying CALIO administrator session...
      </div>
    );
  }

  if (!admin) {
    return <LoginPage />;
  }

  const renderPage = () => {
    switch (section) {
      case 'overview':
        return <OverviewPage days={days} />;
      case 'users':
        return <UsersPage />;
      case 'admins':
        return <AdminsPage />;
      case 'providers':
        return <ProvidersPage />;
      case 'usage':
        return <UsagePage days={days} />;
      case 'costs':
        return <CostsPage days={days} />;
      case 'models':
        return <ModelsPage />;
      case 'voice':
        return <VoicePage days={days} />;
      case 'search':
        return <SearchPage days={days} />;
      case 'sessions':
        return <SessionsPage />;
      case 'system':
        return <SystemPage />;
      case 'audit':
        return <AuditPage />;
      case 'settings':
        return <SettingsPage />;
    }
  };

  return (
    <AdminLayout
      active={section}
      onSelect={setSection}
      days={days}
      onDaysChange={setDays}
      dark={dark}
      onToggleDark={() => setDark((d) => !d)}
    >
      {renderPage()}
    </AdminLayout>
  );
};

export const App: React.FC = () => (
  <AuthProvider>
    <AdminShell />
  </AuthProvider>
);

export default App;
