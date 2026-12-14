import React, { createContext, useCallback, useContext, useEffect, useState } from 'react';
import { apiFetch, setCsrfToken } from '../services/api/client';
import type { AdminUser } from '../types/admin';

interface AuthContextValue {
  admin: AdminUser | null;
  loading: boolean;
  login: (
    email: string,
    password: string,
    mfaCode?: string,
    recoveryCode?: string
  ) => Promise<{ mfaRequired: boolean }>;
  logout: () => Promise<void>;
  refreshMe: () => Promise<void>;
}

const AuthContext = createContext<AuthContextValue | null>(null);

export const AuthProvider: React.FC<{ children: React.ReactNode }> = ({ children }) => {
  const [admin, setAdmin] = useState<AdminUser | null>(null);
  const [loading, setLoading] = useState(true);

  const refreshMe = useCallback(async () => {
    try {
      const me = await apiFetch<AdminUser>('/api/v1/admin/auth/me');
      setAdmin(me);
    } catch {
      setAdmin(null);
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    void refreshMe();
  }, [refreshMe]);

  const login = async (
    email: string,
    password: string,
    mfaCode?: string,
    recoveryCode?: string
  ): Promise<{ mfaRequired: boolean }> => {
    const res = await apiFetch<{
      mfa_required?: boolean;
      csrf_token?: string;
      admin?: AdminUser;
    }>('/api/v1/admin/auth/login', {
      method: 'POST',
      body: JSON.stringify({
        email,
        password,
        ...(mfaCode ? { mfa_code: mfaCode } : {}),
        ...(recoveryCode ? { recovery_code: recoveryCode } : {}),
      }),
    });

    if (res.mfa_required) {
      return { mfaRequired: true };
    }

    if (res.csrf_token) {
      setCsrfToken(res.csrf_token);
    }
    if (res.admin) {
      setAdmin(res.admin);
    } else {
      await refreshMe();
    }
    return { mfaRequired: false };
  };

  const logout = async () => {
    try {
      await apiFetch('/api/v1/admin/auth/logout', { method: 'POST' });
    } finally {
      setCsrfToken(null);
      setAdmin(null);
    }
  };

  return (
    <AuthContext.Provider value={{ admin, loading, login, logout, refreshMe }}>
      {children}
    </AuthContext.Provider>
  );
};

export function useAuth(): AuthContextValue {
  const ctx = useContext(AuthContext);
  if (!ctx) throw new Error('useAuth must be used inside AuthProvider');
  return ctx;
}
