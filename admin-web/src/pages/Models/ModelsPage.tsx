import React, { useCallback, useEffect, useState } from 'react';
import { EmptyState, fmtTime } from '../../components/Charts';
import { apiFetch } from '../../services/api/client';

export const ModelsPage: React.FC = () => {
  const [models, setModels] = useState<Array<Record<string, unknown>>>([]);

  const load = useCallback(async () => {
    const res = await apiFetch<Array<Record<string, unknown>>>('/api/v1/admin/models');
    setModels(res);
  }, []);

  useEffect(() => {
    void load();
  }, [load]);

  const setDefault = async (id: string) => {
    await apiFetch(`/api/v1/admin/models/${id}`, { method: 'PATCH', body: JSON.stringify({ is_default: true }) });
    await load();
  };

  const toggleActive = async (id: string, next: boolean) => {
    await apiFetch(`/api/v1/admin/models/${id}`, { method: 'PATCH', body: JSON.stringify({ is_active: next }) });
    await load();
  };

  return (
    <div className="card">
      <div className="card-header"><h3 className="card-title">AI Model Management</h3></div>
      {!models.length ? <EmptyState message="No models configured." /> : (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Provider</th><th>Model ID</th><th>Category</th><th>Status</th><th>Default</th><th>Requests / Errors</th><th>Last Used</th><th>Actions</th></tr></thead>
            <tbody>
              {models.map((m) => (
                <tr key={String(m.id)}>
                  <td>{String(m.provider)}</td>
                  <td><code>{String(m.model_id)}</code></td>
                  <td>{String(m.category)}</td>
                  <td><span className={`badge ${m.is_active ? 'badge-success' : 'badge-neutral'}`}>{m.is_active ? 'Active' : 'Inactive'}</span></td>
                  <td>{m.is_default ? <span className="badge badge-success">Default</span> : '—'}</td>
                  <td>{String(m.requests)} / {String(m.errors)}</td>
                  <td>{fmtTime(m.last_used_at as number | null)}</td>
                  <td>
                    <div className="toolbar">
                      {!m.is_default ? <button className="btn btn-sm" onClick={() => void setDefault(String(m.id))}>Set Default</button> : null}
                      <button className="btn btn-sm" onClick={() => void toggleActive(String(m.id), !m.is_active)}>
                        {m.is_active ? 'Disable' : 'Enable'}
                      </button>
                    </div>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
};
