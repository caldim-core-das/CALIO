import React from 'react';

export const KpiCard: React.FC<{
  label: string;
  value: string | number;
  sub?: string;
}> = ({ label, value, sub }) => (
  <div className="card">
    <div className="kpi-label">{label}</div>
    <div className="kpi-value">{value}</div>
    {sub ? <div className="kpi-sub">{sub}</div> : null}
  </div>
);

export const EmptyState: React.FC<{ message: string }> = ({ message }) => (
  <div className="empty-state">{message}</div>
);

export const SimpleBarChart: React.FC<{
  data: Array<{ label: string; value: number; secondary?: number }>;
  emptyText?: string;
}> = ({ data, emptyText = 'No recorded events for this period.' }) => {
  if (!data.length) return <EmptyState message={emptyText} />;
  const max = Math.max(...data.map((d) => d.value), 1);

  return (
    <div style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
      {data.slice(0, 12).map((d) => (
        <div key={d.label} style={{ display: 'flex', alignItems: 'center', gap: 10, fontSize: 12 }}>
          <div style={{ width: 110, color: 'var(--text-muted)', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
            {d.label}
          </div>
          <div style={{ flex: 1, height: 10, background: 'var(--surface-alt)', borderRadius: 999, overflow: 'hidden' }}>
            <div
              style={{
                width: `${Math.max(3, Math.round((d.value / max) * 100))}%`,
                height: '100%',
                background: 'var(--accent)',
                borderRadius: 999,
              }}
            />
          </div>
          <div style={{ width: 54, textAlign: 'right', fontWeight: 600 }}>{d.value}</div>
        </div>
      ))}
    </div>
  );
};

export function fmtTime(ts: number | null | undefined): string {
  if (!ts) return '—';
  return new Date(ts * 1000).toLocaleString();
}
