import React, { useEffect, useState } from 'react';
import { EmptyState, KpiCard, fmtTime } from '../../components/Charts';
import { apiFetch } from '../../services/api/client';

export const VoicePage: React.FC<{ days: number }> = ({ days }) => {
  const [data, setData] = useState<{ summary: Record<string, number>; by_provider: Array<Record<string, unknown>> } | null>(null);
  const [sessions, setSessions] = useState<Array<Record<string, unknown>>>([]);

  useEffect(() => {
    void Promise.all([
      apiFetch<{ summary: Record<string, number>; by_provider: Array<Record<string, unknown>> }>(`/api/v1/admin/voice/summary?days=${days}`),
      apiFetch<Array<Record<string, unknown>>>('/api/v1/admin/voice/sessions?limit=50'),
    ]).then(([d, s]) => {
      setData(d);
      setSessions(s);
    });
  }, [days]);

  if (!data) return <div className="card"><EmptyState message="Loading voice analytics..." /></div>;
  const s = data.summary;

  return (
    <div style={{ display: 'flex', flexDirection: 'column', gap: 16 }}>
      <div className="kpi-grid">
        <KpiCard label="Total Voice Sessions" value={s.total_sessions || 0} />
        <KpiCard label="Connected / Failed" value={`${s.connected_success || 0} / ${s.failures || 0}`} />
        <KpiCard label="Total Duration" value={`${Math.round(s.total_duration_seconds || 0)} s`} />
        <KpiCard label="Avg Session Length" value={`${Math.round(s.avg_duration_seconds || 0)} s`} />
        <KpiCard label="Reconnects / Barge-ins" value={`${s.reconnects || 0} / ${s.barge_ins || 0}`} />
        <KpiCard label="ASR / TTS Sessions" value={`${s.asr_sessions || 0} / ${s.tts_sessions || 0}`} />
      </div>

      <div className="card">
        <div className="card-header"><h3 className="card-title">Recent Voice Sessions (Metadata Only — No Transcripts)</h3></div>
        {!sessions.length ? <EmptyState message="No voice sessions recorded yet." /> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Started</th><th>User ID</th><th>Provider</th><th>Model</th><th>Connected</th><th>Error</th></tr></thead>
              <tbody>
                {sessions.map((v) => (
                  <tr key={String(v.id)}>
                    <td>{fmtTime(Number(v.started_at))}</td>
                    <td><code>{String(v.user_id || '—')}</code></td>
                    <td>{String(v.provider)}</td>
                    <td><code>{String(v.model || '—')}</code></td>
                    <td><span className={`badge ${v.connected_ok ? 'badge-success' : 'badge-danger'}`}>{v.connected_ok ? 'OK' : 'Failed'}</span></td>
                    <td>{String(v.error_category || '—')}</td>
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
