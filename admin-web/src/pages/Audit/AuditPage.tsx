import React, { useCallback, useEffect, useState } from 'react';
import { EmptyState, fmtTime } from '../../components/Charts';
import { apiFetch } from '../../services/api/client';

export const AuditPage: React.FC = () => {
  const [actionFilter, setActionFilter] = useState('');
  const [logs, setLogs] = useState<Array<Record<string, unknown>>>([]);

  const load = useCallback(async () => {
    const q = actionFilter.trim() ? `?action=${encodeURIComponent(actionFilter.trim())}` : '';
    const res = await apiFetch<Array<Record<string, unknown>>>(`/api/v1/admin/audit-logs${q}`);
    setLogs(res);
  }, [actionFilter]);

  useEffect(() => {
    void load();
  }, [load]);

  return (
    <div className="card">
      <div className="card-header">
        <h3 className="card-title">Administrator Audit Logs</h3>
        <input
          className="input"
          placeholder="Filter by action (e.g. login, user, pricing)..."
          value={actionFilter}
          onChange={(e) => setActionFilter(e.target.value)}
        />
      </div>
      {!logs.length ? <EmptyState message="No audit entries found." /> : (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Time</th><th>Admin ID</th><th>Action</th><th>Target</th><th>Summary</th><th>IP</th><th>Status</th></tr></thead>
            <tbody>
              {logs.map((l) => (
                <tr key={String(l.id)}>
                  <td>{fmtTime(Number(l.created_at))}</td>
                  <td><code>{String(l.admin_id || 'anonymous')}</code></td>
                  <td><code>{String(l.action)}</code></td>
                  <td><code>{String(l.target_entity || '—')}</code></td>
                  <td>{String(l.summary || '—')}</td>
                  <td><code>{String(l.source_ip || '—')}</code></td>
                  <td><span className={`badge ${l.success ? 'badge-success' : 'badge-danger'}`}>{l.success ? 'OK' : 'Denied'}</span></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
};
