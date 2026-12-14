import React, { useCallback, useEffect, useState } from 'react';
import { EmptyState, fmtTime } from '../../components/Charts';
import { useAuth } from '../../context/AuthContext';
import { apiFetch } from '../../services/api/client';

export const SessionsPage: React.FC = () => {
  const { admin } = useAuth();
  const [data, setData] = useState<{ user_sessions: Array<Record<string, unknown>>; admin_sessions: Array<Record<string, unknown>> } | null>(null);

  const load = useCallback(async () => {
    const res = await apiFetch<{ user_sessions: Array<Record<string, unknown>>; admin_sessions: Array<Record<string, unknown>> }>('/api/v1/admin/sessions');
    setData(res);
  }, []);

  useEffect(() => {
    void load();
  }, [load]);

  const revoke = async (id: string) => {
    await apiFetch(`/api/v1/admin/sessions/${id}/revoke`, { method: 'POST' });
    await load();
  };

  const revokeAllAdmins = async () => {
    await apiFetch('/api/v1/admin/sessions/revoke-all-admins', { method: 'POST' });
    await load();
  };

  if (!data) return <div className="card"><EmptyState message="Loading active and revoked sessions..." /></div>;

  return (
    <div style={{ display: 'flex', flexDirection: 'column', gap: 16 }}>
      <div className="card">
        <div className="card-header">
          <h3 className="card-title">Administrator Sessions</h3>
          {admin?.role === 'super_admin' ? (
            <button className="btn btn-sm btn-danger" onClick={() => void revokeAllAdmins()}>Revoke All Admin Sessions</button>
          ) : null}
        </div>
        {!data.admin_sessions.length ? <EmptyState message="No admin sessions." /> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Admin</th><th>Role</th><th>IP</th><th>Created</th><th>Expires</th><th>Status</th><th>Action</th></tr></thead>
              <tbody>
                {data.admin_sessions.map((s) => {
                  const active = !s.revoked_at && Number(s.expires_at) > Date.now() / 1000;
                  return (
                    <tr key={String(s.id)}>
                      <td>{String(s.email)}</td>
                      <td>{String(s.role)}</td>
                      <td><code>{String(s.ip_address || '—')}</code></td>
                      <td>{fmtTime(Number(s.created_at))}</td>
                      <td>{fmtTime(Number(s.expires_at))}</td>
                      <td><span className={`badge ${active ? 'badge-success' : 'badge-neutral'}`}>{s.revoked_at ? 'Revoked' : (active ? 'Active' : 'Expired')}</span></td>
                      <td>{active ? <button className="btn btn-sm" onClick={() => void revoke(String(s.id))}>Revoke</button> : '—'}</td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        )}
      </div>

      <div className="card">
        <div className="card-header"><h3 className="card-title">Mobile User Sessions</h3></div>
        {!data.user_sessions.length ? <EmptyState message="No user refresh sessions." /> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>User</th><th>Created</th><th>Last Used</th><th>Expires</th><th>Status</th><th>Action</th></tr></thead>
              <tbody>
                {data.user_sessions.map((s) => {
                  const active = !s.revoked_at && Number(s.expires_at) > Date.now() / 1000;
                  return (
                    <tr key={String(s.id)}>
                      <td>{String(s.email)}</td>
                      <td>{fmtTime(Number(s.created_at))}</td>
                      <td>{fmtTime(Number(s.last_used_at))}</td>
                      <td>{fmtTime(Number(s.expires_at))}</td>
                      <td><span className={`badge ${active ? 'badge-success' : 'badge-neutral'}`}>{s.revoked_at ? 'Revoked' : (active ? 'Active' : 'Expired')}</span></td>
                      <td>{active ? <button className="btn btn-sm" onClick={() => void revoke(String(s.id))}>Revoke</button> : '—'}</td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        )}
      </div>
    </div>
  );
};
