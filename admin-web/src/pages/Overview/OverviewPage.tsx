import React, { useEffect, useState } from 'react';
import { EmptyState, KpiCard, SimpleBarChart } from '../../components/Charts';
import { apiFetch } from '../../services/api/client';
import type { OverviewResponse } from '../../types/admin';

export const OverviewPage: React.FC<{ days: number }> = ({ days }) => {
  const [data, setData] = useState<OverviewResponse | null>(null);
  const [sysHealth, setSysHealth] = useState<Record<string, unknown> | null>(null);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    let active = true;
    Promise.all([
      apiFetch<OverviewResponse>(`/api/v1/admin/dashboard/overview?days=${days}`),
      apiFetch<Record<string, unknown>>('/api/v1/admin/system/health'),
    ])
      .then(([ov, sh]) => {
        if (!active) return;
        setData(ov);
        setSysHealth(sh);
        setError(null);
      })
      .catch((e) => {
        if (active) setError(e.message || 'Failed to load dashboard overview');
      });
    return () => {
      active = false;
    };
  }, [days]);

  if (error) return <div className="error-banner">{error}</div>;
  if (!data) return <div className="card"><EmptyState message="Loading Command Center metrics..." /></div>;

  const k = data.kpis;
  const expenditure =
    k.estimated_expenditure !== null
      ? `${k.currency === 'INR' ? '₹' : '$'}${k.estimated_expenditure.toFixed(4)}`
      : 'Pricing not configured';

  return (
    <>
      <div className="kpi-grid">
        <KpiCard label="Total Registered Users" value={k.total_users} sub={`${k.active_users} active`} />
        <KpiCard label="New Users Today" value={k.new_today} sub={`${k.new_month} in last 30d`} />
        <KpiCard label="Active Refresh Sessions" value={k.active_sessions} />
        <KpiCard label="API Requests Today" value={k.api_requests_today} sub={`${k.api_requests_month} in last 30d`} />
        <KpiCard label="Successful / Failed (24h)" value={`${k.successful_requests_today} / ${k.failed_requests_today}`} />
        <KpiCard label="HTTP 429 Rate Limits (24h)" value={k.rate_limit_429_today} />
        <KpiCard label="Voice / Live Sessions" value={k.gemini_live_sessions} sub={`${Math.round(k.total_voice_duration_seconds)}s recorded`} />
        <KpiCard label="Web Search Requests" value={k.web_search_requests} />
        <KpiCard label="Estimated Expenditure (30d)" value={expenditure} sub="Estimated from configured model pricing" />
      </div>

      <div className="grid-2">
        <div className="card">
          <div className="card-header"><h3 className="card-title">API Request Volume</h3></div>
          <SimpleBarChart data={data.charts.api_volume.map((d) => ({ label: d.day, value: d.requests }))} />
        </div>
        <div className="card">
          <div className="card-header"><h3 className="card-title">Provider Usage Distribution</h3></div>
          <SimpleBarChart data={data.charts.provider_distribution.map((p) => ({ label: p.provider, value: p.requests }))} />
        </div>
        <div className="card">
          <div className="card-header"><h3 className="card-title">Model Usage Distribution</h3></div>
          <SimpleBarChart data={data.charts.model_distribution.map((m) => ({ label: m.model, value: m.requests }))} />
        </div>
        <div className="card">
          <div className="card-header"><h3 className="card-title">Voice Sessions Over Time</h3></div>
          <SimpleBarChart data={data.charts.voice_over_time.map((v) => ({ label: v.day, value: v.sessions }))} />
        </div>
      </div>

      {sysHealth ? (
        <div className="card">
          <div className="card-header"><h3 className="card-title">System & Provider Readiness</h3></div>
          <div className="toolbar">
            <span className="badge badge-success">FastAPI: {String(sysHealth.fastapi)}</span>
            <span className="badge badge-neutral">Env: {String(sysHealth.environment)}</span>
            <span className={`badge ${sysHealth.tls_cert_present ? 'badge-success' : 'badge-warning'}`}>
              TLS Cert: {sysHealth.tls_cert_present ? 'Present' : 'Local / Not mounted'}
            </span>
          </div>
        </div>
      ) : null}
    </>
  );
};
