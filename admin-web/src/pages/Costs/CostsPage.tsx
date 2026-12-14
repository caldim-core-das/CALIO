import React, { useCallback, useEffect, useState } from 'react';
import { EmptyState, KpiCard, SimpleBarChart } from '../../components/Charts';
import { apiFetch } from '../../services/api/client';

export const CostsPage: React.FC<{ days: number }> = ({ days }) => {
  const [summary, setSummary] = useState<Record<string, unknown> | null>(null);
  const [breakdown, setBreakdown] = useState<Array<Record<string, unknown>>>([]);
  const [provider, setProvider] = useState('groq');
  const [model, setModel] = useState('openai/gpt-oss-20b');
  const [inPrice, setInPrice] = useState('0.10');
  const [outPrice, setOutPrice] = useState('0.30');
  const [currency, setCurrency] = useState('USD');
  const [savedMsg, setSavedMsg] = useState<string | null>(null);

  const load = useCallback(async () => {
    const [s, b] = await Promise.all([
      apiFetch<Record<string, unknown>>(`/api/v1/admin/costs/summary?days=${days}`),
      apiFetch<{ items: Array<Record<string, unknown>> }>(`/api/v1/admin/costs/breakdown?days=${days}`),
    ]);
    setSummary(s);
    setBreakdown(b.items || []);
  }, [days]);

  useEffect(() => {
    void load();
  }, [load]);

  const savePrice = async (e: React.FormEvent) => {
    e.preventDefault();
    await apiFetch(`/api/v1/admin/pricing/${encodeURIComponent(provider)}/${model}`, {
      method: 'PUT',
      body: JSON.stringify({
        input_price_per_million: Number(inPrice),
        output_price_per_million: Number(outPrice),
        currency,
      }),
    });
    setSavedMsg(`Saved pricing for ${provider}/${model}`);
    await load();
  };

  if (!summary) return <div className="card"><EmptyState message="Loading cost analytics..." /></div>;

  const sym = summary.currency === 'INR' ? '₹' : '$';
  const est = summary.estimated_total !== null ? `${sym}${Number(summary.estimated_total).toFixed(4)}` : String(summary.status_message);

  return (
    <div style={{ display: 'flex', flexDirection: 'column', gap: 16 }}>
      <div className="kpi-grid">
        <KpiCard label="Estimated Expenditure" value={est} sub="Clearly estimated from configured pricing" />
        <KpiCard label="Priced Events" value={Number(summary.priced_events || 0)} />
        <KpiCard label="Unpriced Events" value={Number(summary.unpriced_events || 0)} />
      </div>

      <div className="card">
        <div className="card-header"><h3 className="card-title">Configure Model Pricing (per 1M tokens)</h3></div>
        {savedMsg ? <div style={{ color: 'var(--success)', fontSize: 13, marginBottom: 10 }}>{savedMsg}</div> : null}
        <form onSubmit={savePrice} className="toolbar">
          <input className="input" value={provider} onChange={(e) => setProvider(e.target.value)} placeholder="Provider" required />
          <input className="input" value={model} onChange={(e) => setModel(e.target.value)} placeholder="Model ID" required />
          <input className="input" type="number" step="0.0001" value={inPrice} onChange={(e) => setInPrice(e.target.value)} placeholder="Input / 1M" required />
          <input className="input" type="number" step="0.0001" value={outPrice} onChange={(e) => setOutPrice(e.target.value)} placeholder="Output / 1M" required />
          <select className="select" value={currency} onChange={(e) => setCurrency(e.target.value)}>
            <option value="USD">USD</option>
            <option value="INR">INR</option>
          </select>
          <button className="btn btn-primary" type="submit">Save Pricing</button>
        </form>
      </div>

      <div className="grid-2">
        <div className="card">
          <div className="card-header"><h3 className="card-title">Daily Estimated Cost ({String(summary.currency)})</h3></div>
          <SimpleBarChart
            data={((summary.daily as Array<{ day: string; estimated_cost: number }>) || []).map((d) => ({
              label: d.day,
              value: Number(d.estimated_cost.toFixed(4)),
            }))}
            emptyText="Cost unavailable — pricing not configured or no priced events."
          />
        </div>
        <div className="card">
          <div className="card-header"><h3 className="card-title">Model Cost Breakdown</h3></div>
          {!breakdown.length ? <EmptyState message="No usage data to estimate." /> : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Provider</th><th>Model</th><th>Requests</th><th>Estimated Cost</th></tr></thead>
                <tbody>
                  {breakdown.map((b) => (
                    <tr key={`${b.provider}:${b.model}`}>
                      <td>{String(b.provider)}</td>
                      <td><code>{String(b.model)}</code></td>
                      <td>{String(b.requests)}</td>
                      <td>{b.priced ? `${sym}${Number(b.estimated_cost).toFixed(5)}` : 'Pricing not configured'}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </div>
      </div>
    </div>
  );
};
