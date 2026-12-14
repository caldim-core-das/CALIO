import React, { useCallback, useEffect, useState } from 'react';
import { EmptyState, fmtTime } from '../../components/Charts';
import { useAuth } from '../../context/AuthContext';
import { apiFetch } from '../../services/api/client';
import type { EndUserRow } from '../../types/admin';

export const UsersPage: React.FC = () => {
  const { admin } = useAuth();
  const [items, setItems] = useState<EndUserRow[]>([]);
  const [total, setTotal] = useState(0);
  const [search, setSearch] = useState('');
  const [statusFilter, setStatusFilter] = useState('all');
  const [page, setPage] = useState(1);
  const [selectedUser, setSelectedUser] = useState<Record<string, unknown> | null>(null);
  const [error, setError] = useState<string | null>(null);

  const load = useCallback(async () => {
    try {
      const q = new URLSearchParams({
        search,
        status_filter: statusFilter,
        page: String(page),
        page_size: '20',
      });
      const res = await apiFetch<{ items: EndUserRow[]; total: number }>(`/api/v1/admin/users?${q.toString()}`);
      setItems(res.items);
      setTotal(res.total);
      setError(null);
    } catch (e: unknown) {
      setError(e instanceof Error ? e.message : 'Failed to load users');
    }
  }, [search, statusFilter, page]);

  useEffect(() => {
    void load();
  }, [load]);

  const openDetail = async (userId: string) => {
    const detail = await apiFetch<Record<string, unknown>>(`/api/v1/admin/users/${userId}`);
    setSelectedUser(detail);
  };

  const toggleStatus = async (userId: string, nextActive: boolean) => {
    await apiFetch(`/api/v1/admin/users/${userId}/status`, {
      method: 'PATCH',
      body: JSON.stringify({ is_active: nextActive }),
    });
    await load();
    if (selectedUser) await openDetail(userId);
  };

  const revokeAll = async (userId: string) => {
    await apiFetch(`/api/v1/admin/users/${userId}/revoke-sessions`, { method: 'POST' });
    await load();
    if (selectedUser) await openDetail(userId);
  };

  const exportCsv = () => {
    const header = 'user_id,name,email,is_active,created_at,last_login_at,active_sessions,total_api_requests\n';
    const rows = items
      .map((u) => [u.id, `"${u.name.replace(/"/g, '""')}"`, u.email, u.is_active, u.created_at, u.last_login_at ?? '', u.active_sessions, u.total_api_requests].join(','))
      .join('\n');
    const blob = new Blob([header + rows], { type: 'text/csv;charset=utf-8;' });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = 'calio_users.csv';
    a.click();
    URL.revokeObjectURL(url);
  };

  const canMutate = admin?.role === 'super_admin' || admin?.role === 'admin';

  return (
    <div style={{ display: 'flex', flexDirection: 'column', gap: 16 }}>
      {error ? <div className="error-banner">{error}</div> : null}

      <div className="card">
        <div className="toolbar" style={{ justifyContent: 'space-between', marginBottom: 14 }}>
          <div className="toolbar">
            <input
              className="input"
              placeholder="Search name, email, or user ID..."
              value={search}
              onChange={(e) => {
                setPage(1);
                setSearch(e.target.value);
              }}
            />
            <select
              className="select"
              value={statusFilter}
              onChange={(e) => {
                setPage(1);
                setStatusFilter(e.target.value);
              }}
            >
              <option value="all">All Statuses</option>
              <option value="active">Active</option>
              <option value="inactive">Deactivated</option>
              <option value="verified">Email Verified</option>
              <option value="unverified">Pending Verification</option>
            </select>
          </div>
          <button className="btn btn-sm" onClick={exportCsv} disabled={!items.length}>
            Export CSV
          </button>
        </div>

        {!items.length ? (
          <EmptyState message="No matching user accounts found." />
        ) : (
          <div className="table-wrap">
            <table>
              <thead>
                <tr>
                  <th>User ID</th>
                  <th>Name</th>
                  <th>Email</th>
                  <th>Registered</th>
                  <th>Last Login</th>
                  <th>Email Verification</th>
                  <th>Status</th>
                  <th>Sessions</th>
                  <th>API Requests</th>
                  <th>Actions</th>
                </tr>
              </thead>
              <tbody>
                {items.map((u) => (
                  <tr key={u.id}>
                    <td><code>{u.id}</code></td>
                    <td>{u.name}</td>
                    <td>{u.email}</td>
                    <td>{fmtTime(u.created_at)}</td>
                    <td>{fmtTime(u.last_login_at)}</td>
                    <td>
                      {u.email_verified_at ? (
                        <div>
                          <span className="badge badge-success">Verified</span>
                          <div style={{ fontSize: 11, color: 'var(--text-muted)', marginTop: 2 }}>
                            {fmtTime(u.email_verified_at)}
                          </div>
                        </div>
                      ) : (
                        <span className="badge badge-warning">Pending Verification</span>
                      )}
                    </td>
                    <td>
                      <span className={`badge ${u.is_active ? 'badge-success' : 'badge-danger'}`}>
                        {u.is_active ? 'Active' : 'Inactive'}
                      </span>
                    </td>
                    <td>{u.active_sessions}</td>
                    <td>{u.total_api_requests}</td>
                    <td>
                      <div className="toolbar">
                        <button className="btn btn-sm" onClick={() => void openDetail(u.id)}>View</button>
                        {canMutate ? (
                          <button
                            className="btn btn-sm"
                            onClick={() => void toggleStatus(u.id, !u.is_active)}
                          >
                            {u.is_active ? 'Deactivate' : 'Reactivate'}
                          </button>
                        ) : null}
                      </div>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}

        <div className="toolbar" style={{ justifyContent: 'space-between', marginTop: 14 }}>
          <span style={{ fontSize: 12, color: 'var(--text-muted)' }}>Total: {total}</span>
          <div className="toolbar">
            <button className="btn btn-sm" disabled={page <= 1} onClick={() => setPage((p) => p - 1)}>Prev</button>
            <span style={{ fontSize: 12 }}>Page {page}</span>
            <button className="btn btn-sm" disabled={page * 20 >= total} onClick={() => setPage((p) => p + 1)}>Next</button>
          </div>
        </div>
      </div>

      {selectedUser ? (
        <div className="card">
          <div className="card-header">
            <h3 className="card-title">
              User Detail — {(selectedUser.user as EndUserRow).name} ({(selectedUser.user as EndUserRow).email})
            </h3>
            <div className="toolbar">
              {canMutate ? (
                <button className="btn btn-sm btn-danger" onClick={() => void revokeAll((selectedUser.user as EndUserRow).id)}>
                  Revoke All Sessions
                </button>
              ) : null}
              <button className="btn btn-sm" onClick={() => setSelectedUser(null)}>Close</button>
            </div>
          </div>
          <pre style={{ fontSize: 12, overflowX: 'auto', margin: 0, background: 'var(--surface-alt)', padding: 12, borderRadius: 8 }}>
            {JSON.stringify(selectedUser, null, 2)}
          </pre>
        </div>
      ) : null}
    </div>
  );
};
