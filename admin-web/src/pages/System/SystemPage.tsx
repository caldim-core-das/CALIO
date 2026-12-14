import React, { useEffect, useState } from 'react';
import { EmptyState, KpiCard } from '../../components/Charts';
import { apiFetch } from '../../services/api/client';

export const SystemPage: React.FC = () => {
  const [health, setHealth] = useState<Record<string, unknown> | null>(null);
  const [res, setRes] = useState<Record<string, unknown> | null>(null);
  const [dbs, setDbs] = useState<Array<Record<string, unknown>>>([]);

  useEffect(() => {
    void Promise.all([
      apiFetch<Record<string, unknown>>('/api/v1/admin/system/health'),
      apiFetch<Record<string, unknown>>('/api/v1/admin/system/resources'),
      apiFetch<{ databases: Array<Record<string, unknown>> }>('/api/v1/admin/system/databases'),
    ]).then(([h, r, d]) => {
      setHealth(h);
      setRes(r);
      setDbs(d.databases || []);
    });
  }, []);

  if (!health || !res) return <div className="card"><EmptyState message="Loading system telemetry..." /></div>;

  const memTotalMb = res.mem_total_kb ? Math.round(Number(res.mem_total_kb) / 1024) : null;
  const memAvailMb = res.mem_available_kb ? Math.round(Number(res.mem_available_kb) / 1024) : null;
  const diskFreeGb = (Number(res.disk_free_bytes || 0) / (1024 ** 3)).toFixed(1);
  const diskTotalGb = (Number(res.disk_total_bytes || 0) / (1024 ** 3)).toFixed(1);

  return (
    <div style={{ display: 'flex', flexDirection: 'column', gap: 16 }}>
      <div className="kpi-grid">
        <KpiCard label="FastAPI Status" value={String(health.fastapi).toUpperCase()} sub={String(health.environment)} />
        <KpiCard label="CPU Cores" value={String(res.cpu_count || '—')} sub={res.load_avg ? `Load: ${(res.load_avg as number[]).map((n) => n.toFixed(2)).join(', ')}` : undefined} />
        <KpiCard label="RAM Available" value={memTotalMb ? `${memAvailMb} / ${memTotalMb} MiB` : 'Windows / N/A'} />
        <KpiCard label="Disk Free" value={`${diskFreeGb} / ${diskTotalGb} GB`} />
        <KpiCard label="TLS Certificate" value={health.tls_cert_present ? 'Active' : 'Not present locally'} />
      </div>

      <div className="card">
        <div className="card-header"><h3 className="card-title">SQLite Database Health & Sizes</h3></div>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Database</th><th>Status</th><th>Size</th><th>PRAGMA integrity_check</th></tr></thead>
            <tbody>
              {dbs.map((d) => (
                <tr key={String(d.name)}>
                  <td><code>{String(d.name)}</code></td>
                  <td><span className={`badge ${d.exists ? 'badge-success' : 'badge-warning'}`}>{d.exists ? 'Present' : 'Not initialized'}</span></td>
                  <td>{(Number(d.size_bytes || 0) / 1024).toFixed(1)} KB</td>
                  <td><code>{String(d.integrity)}</code></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </div>
    </div>
  );
};
