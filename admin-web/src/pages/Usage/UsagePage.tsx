import React, { useEffect, useState } from 'react';
import { EmptyState, KpiCard, fmtTime } from '../../components/Charts';
import { apiFetch } from '../../services/api/client';

export const UsagePage: React.FC<{ days: number }> = ({ days }) => {
  const [summary, setSummary] = useState<Record<string, number> | null>(null);
  const [byProvider, setByProvider] = useState<Array<Record<string, unknown>>>([]);
  const [events, setEvents] = useState<Array<Record<string, unknown>>>([]);

  useEffect(() => {
    void Promise.all([
      apiFetch<Record<string, number>>(`/api/v1/admin/usage/summary?days=${days}`),
      apiFetch<Array<Record<string, unknown>>>(`/api/v1/admin/usage/providers?days=${days}`),
      apiFetch<Array<Record<string, unknown>>>('/api/v1/admin/usage/events?limit=100'),
    ]).then(([s, p, e]) => {
      setSummary(s);
      setByProvider(p);
      setEvents(e);
    });
  }, [days]);

  if (!summary) return <div className="card"><EmptyState message="Loading API usage analytics..." /></div>;

  return (
    <div style={{ display: 'flex', flexDirection: 'column', gap: 16 }}>
      <div className="kpi-grid">
        <KpiCard label="Total Outgoing API Calls" value={summary.total_requests || 0} />
        <KpiCard label="Successful / Failed" value={`${summary.successful || 0} / ${summary.failed || 0}`} />
        <KpiCard label="HTTP 429 / 403 / Timeouts" value={`${summary.rate_limit_429 || 0} / ${summary.forbidden_403 || 0} / ${summary.timeouts || 0}`} />
        <KpiCard label="Avg Latency" value={`${Math.round(summary.avg_latency_ms || 0)} ms`} />
        <KpiCard label="Observed Input Tokens" value={summary.total_input_tokens || 0} sub="Only recorded when provider returns usage" />
        <KpiCard label="Observed Output Tokens" value={summary.total_output_tokens || 0} />
      </div>

      <div className="card">
        <div className="card-header"><h3 className="card-title">Provider Breakdown</h3></div>
        {!byProvider.length ? <EmptyState message="No provider usage recorded yet." /> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Provider</th><th>Requests</th><th>Success</th><th>Failed</th><th>429</th><th>Avg ms</th><th>In / Out Tokens</th></tr></thead>
              <tbody>
                {byProvider.map((r) => (
                  <tr key={String(r.provider)}>
                    <td><strong>{String(r.provider)}</strong></td>
                    <td>{String(r.requests)}</td>
                    <td>{String(r.successful)}</td>
                    <td>{String(r.failed)}</td>
                    <td>{String(r.rate_limit_429)}</td>
                    <td>{Math.round(Number(r.avg_latency_ms || 0))}</td>
                    <td>{String(r.input_tokens ?? 'N/A')} / {String(r.output_tokens ?? 'N/A')}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </div>

      <div className="card">
        <div className="card-header"><h3 className="card-title">Recent Provider Calls</h3></div>
        {!events.length ? <EmptyState message="No recent usage events." /> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Time</th><th>Provider</th><th>Model</th><th>Category</th><th>User</th><th>Status</th><th>Duration</th></tr></thead>
              <tbody>
                {events.slice(0, 50).map((e) => (
                  <tr key={String(e.id)}>
                    <td>{fmtTime(Number(e.request_ts))}</td>
                    <td>{String(e.provider)}</td>
                    <td><code>{String(e.model || '—')}</code></td>
                    <td>{String(e.request_category)}</td>
                    <td><code>{String(e.user_id || '—')}</code></td>
                    <td><span className={`badge ${e.success ? 'badge-success' : 'badge-danger'}`}>{e.http_status ? `HTTP ${e.http_status}` : (e.success ? 'OK' : String(e.error_category || 'Fail'))}</span></td>
                    <td>{String(e.duration_ms)} ms</td>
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
