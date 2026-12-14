import React, { useCallback, useEffect, useState } from 'react';
import { EmptyState, fmtTime } from '../../components/Charts';
import { useAuth } from '../../context/AuthContext';
import { apiFetch, ApiError } from '../../services/api/client';

interface AdminRow {
  id: string;
  name: string;
  email: string;
  role: string;
  is_active: boolean;
  mfa_enabled: boolean;
  created_at: number;
  last_login_at: number | null;
}

export const AdminsPage: React.FC = () => {
  const { admin } = useAuth();
  const [admins, setAdmins] = useState<AdminRow[]>([]);
  const [name, setName] = useState('');
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [role, setRole] = useState('admin');
  const [msg, setMsg] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);

  const load = useCallback(async () => {
    try {
      const rows = await apiFetch<AdminRow[]>('/api/v1/admin/admins');
      setAdmins(rows);
      setError(null);
    } catch (e) {
      setError(e instanceof ApiError ? e.message : 'Unable to load administrators');
    }
  }, []);

  useEffect(() => {
    void load();
  }, [load]);

  const handleCreate = async (e: React.FormEvent) => {
    e.preventDefault();
    setMsg(null);
    setError(null);
    try {
      await apiFetch('/api/v1/admin/admins', {
        method: 'POST',
        body: JSON.stringify({ name, email, password, role }),
      });
      setName('');
      setEmail('');
      setPassword('');
      setMsg('Administrator account created.');
      await load();
    } catch (err) {
      setError(err instanceof ApiError ? err.message : 'Create failed');
    }
  };

  const resetMfa = async (id: string) => {
    await apiFetch(`/api/v1/admin/admins/${id}/mfa/reset`, { method: 'POST' });
    await load();
  };

  return (
    <div style={{ display: 'flex', flexDirection: 'column', gap: 16 }}>
      {error ? <div className="error-banner">{error}</div> : null}
      {msg ? <div className="card" style={{ borderColor: 'var(--success)', color: 'var(--success)' }}>{msg}</div> : null}

      {admin?.role === 'super_admin' ? (
        <div className="card">
          <div className="card-header"><h3 className="card-title">Create Administrator</h3></div>
          <form onSubmit={handleCreate} className="toolbar">
            <input className="input" required placeholder="Full name" value={name} onChange={(e) => setName(e.target.value)} />
            <input className="input" required type="email" placeholder="Email" value={email} onChange={(e) => setEmail(e.target.value)} />
            <input className="input" required type="password" minLength={10} placeholder="Password (min 10 chars)" value={password} onChange={(e) => setPassword(e.target.value)} />
            <select className="select" value={role} onChange={(e) => setRole(e.target.value)}>
              <option value="admin">admin</option>
              <option value="support">support</option>
              <option value="super_admin">super_admin</option>
            </select>
            <button className="btn btn-primary" type="submit">Create Admin</button>
          </form>
        </div>
      ) : null}

      <div className="card">
        <div className="card-header"><h3 className="card-title">Administrator Accounts</h3></div>
        {!admins.length ? (
          <EmptyState message="No administrators returned." />
        ) : (
          <div className="table-wrap">
            <table>
              <thead>
                <tr>
                  <th>Name</th>
                  <th>Email</th>
                  <th>Role</th>
                  <th>Status</th>
                  <th>MFA</th>
                  <th>Last Login</th>
                  <th>Actions</th>
                </tr>
              </thead>
              <tbody>
                {admins.map((a) => (
                  <tr key={a.id}>
                    <td>{a.name}</td>
                    <td>{a.email}</td>
                    <td><span className="badge badge-neutral">{a.role}</span></td>
                    <td><span className={`badge ${a.is_active ? 'badge-success' : 'badge-danger'}`}>{a.is_active ? 'Active' : 'Disabled'}</span></td>
                    <td><span className={`badge ${a.mfa_enabled ? 'badge-success' : 'badge-warning'}`}>{a.mfa_enabled ? 'Enabled' : 'Not Set'}</span></td>
                    <td>{fmtTime(a.last_login_at)}</td>
                    <td>
                      {admin?.role === 'super_admin' && a.mfa_enabled ? (
                        <button className="btn btn-sm" onClick={() => void resetMfa(a.id)}>Reset MFA</button>
                      ) : '—'}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </div>
    </div>
  );
};
