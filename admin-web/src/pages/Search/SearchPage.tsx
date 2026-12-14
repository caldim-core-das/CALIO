import React, { useEffect, useState } from 'react';
import { EmptyState, KpiCard, fmtTime } from '../../components/Charts';
import { apiFetch } from '../../services/api/client';

export const SearchPage: React.FC<{ days: number }> = ({ days }) => {
  const [summaryData, setSummaryData] = useState<{ summary: Record<string, number>; recent: Array<Record<string, unknown>> } | null>(null);
  const [providers, setProviders] = useState<Array<Record<string, unknown>>>([]);

  useEffect(() => {
    void Promise.all([
      apiFetch<{ summary: Record<string, number>; recent: Array<Record<string, unknown>> }>(`/api/v1/admin/search/summary?days=${days}`),
      apiFetch<Array<Record<string, unknown>>>(`/api/v1/admin/search/providers?days=${days}`),
    ]).then(([s, p]) => {
      setSummaryData(s);
      setProviders(p);
    });
  }, [days]);

  if (!summaryData) return <div className="card"><EmptyState message="Loading web search analytics..." /></div>;
  const s = summaryData.summary;

  return (
    <div style={{ display: 'flex', flexDirection: 'column', gap: 16 }}>
      <div className="kpi-grid">
        <KpiCard label="Total Search Requests" value={s.total_requests || 0} />
        <KpiCard label="Successful / Failed" value={`${s.successful || 0} / ${s.failed || 0}`} />
        <KpiCard label="HTTP 429 Rate Limits" value={s.rate_limit_429 || 0} />
        <KpiCard label="HTTP 403 Blocked" value={s.forbidden_403 || 0} />
        <KpiCard label="Timeouts" value={s.timeouts || 0} />
        <KpiCard label="Avg Latency" value={`${Math.round(s.avg_latency_ms || 0)} ms`} />
      </div>

      <div className="card">
        <div className="card-header"><h3 className="card-title">Search Provider Performance (Primary vs Fallback)</h3></div>
        {!providers.length ? <EmptyState message="No search events recorded yet." /> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Provider Used</th><th>Requests</th><th>Success</th><th>Failed</th><th>429</th><th>403</th><th>Avg Latency</th></tr></thead>
              <tbody>
                {providers.map((p) => (
                  <tr key={String(p.provider)}>
                    <td><strong>{String(p.provider)}</strong></td>
                    <td>{String(p.requests)}</td>
                    <td>{String(p.successful)}</td>
                    <td>{String(p.failed)}</td>
                    <td>{String(p.rate_limit_429)}</td>
                    <td>{String(p.forbidden_403)}</td>
                    <td>{Math.round(Number(p.avg_latency_ms || 0))} ms</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </div>

      <div className="card">
        <div className="card-header"><h3 className="card-title">Recent Search Diagnostics</h3></div>
        {!summaryData.recent.length ? <EmptyState message="No recent search diagnostics." /> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Time</th><th>Type</th><th>Primary</th><th>Used</th><th>Results</th><th>Status</th><th>Latency</th></tr></thead>
              <tbody>
                {summaryData.recent.slice(0, 40).map((r) => (
                  <tr key={String(r.id)}>
                    <td>{fmtTime(Number(r.created_at))}</td>
                    <td>{String(r.search_type)}</td>
                    <td>{String(r.primary_provider)}</td>
                    <td>{String(r.provider_used)}</td>
                    <td>{String(r.result_count)}</td>
                    <td><span className={`badge ${r.success ? 'badge-success' : 'badge-danger'}`}>{r.success ? 'OK' : String(r.error_category || 'Failed')}</span></td>
                    <td>{String(r.latency_ms)} ms</td>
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
