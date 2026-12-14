import React, { useCallback, useEffect, useState } from 'react';
import { EmptyState, fmtTime } from '../../components/Charts';
import { useAuth } from '../../context/AuthContext';
import { apiFetch, ApiError } from '../../services/api/client';
import type { ProviderSummary } from '../../types/admin';

const ROTATABLE_PROVIDERS = new Set(['gemini_live', 'gemini_search', 'groq', 'assemblyai']);

export const ProvidersPage: React.FC = () => {
  const { admin } = useAuth();
  const [providers, setProviders] = useState<ProviderSummary[]>([]);
  const [rotateProviderObj, setRotateProviderObj] = useState<ProviderSummary | null>(null);
  const [newKey, setNewKey] = useState('');
  const [mfaCode, setMfaCode] = useState('');
  const [modalError, setModalError] = useState<string | null>(null);
  const [isRotating, setIsRotating] = useState(false);
  const [validatingId, setValidatingId] = useState<string | null>(null);
  const [feedback, setFeedback] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);

  const load = useCallback(async () => {
    try {
      const data = await apiFetch<ProviderSummary[]>('/api/v1/admin/providers');
      setProviders(data);
      setError(null);
    } catch (e) {
      setError(e instanceof ApiError ? e.message : 'Failed to load providers');
    }
  }, []);

  useEffect(() => {
    void load();
  }, [load]);

  const validateProvider = async (id: string) => {
    setFeedback(null);
    setError(null);
    setValidatingId(id);
    try {
      const res = await apiFetch<{ provider: string; healthy: boolean; message: string; latency_ms: number }>(
        `/api/v1/admin/providers/${id}/validate`,
        { method: 'POST' }
      );
      setFeedback(`${res.provider}: ${res.healthy ? 'Healthy' : 'Failed'} (${res.message}, ${res.latency_ms}ms)`);
      await load();
    } catch (err) {
      setError(err instanceof ApiError ? err.message : 'Provider validation failed.');
    } finally {
      setValidatingId(null);
    }
  };

  const openRotateDialog = (p: ProviderSummary) => {
    setRotateProviderObj(p);
    setNewKey('');
    setMfaCode('');
    setModalError(null);
    setFeedback(null);
  };

  const closeRotateDialog = () => {
    if (isRotating) return;
    setRotateProviderObj(null);
    setNewKey('');
    setMfaCode('');
    setModalError(null);
  };

  const submitRotate = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!rotateProviderObj || isRotating) return;
    setModalError(null);

    const trimmedKey = newKey.trim();
    if (trimmedKey.length < 12 || /[\r\n\s]/.test(trimmedKey)) {
      setModalError('Invalid API key: must be at least 12 characters with no spaces or line breaks.');
      return;
    }
    if (admin?.mfa_enabled && !/^\d{6}$/.test(mfaCode.trim())) {
      setModalError('Enter a valid 6-digit MFA authenticator code.');
      return;
    }

    setIsRotating(true);
    try {
      const res = await apiFetch<{ rotated: boolean; provider: string; masked_key: string }>(
        `/api/v1/admin/providers/${rotateProviderObj.id}/rotate`,
        {
          method: 'POST',
          body: JSON.stringify({
            api_key: trimmedKey,
            ...(admin?.mfa_enabled ? { mfa_code: mfaCode.trim() } : {}),
          }),
        }
      );
      const targetName = rotateProviderObj.name;
      setRotateProviderObj(null);
      setNewKey('');
      setMfaCode('');
      setModalError(null);
      setFeedback(`Rotated ${targetName} API key successfully (active: ${res.masked_key}).`);
      await load();
    } catch (err) {
      setModalError(err instanceof ApiError ? err.message : 'Key rotation failed.');
    } finally {
      setIsRotating(false);
    }
  };

  return (
    <div style={{ display: 'flex', flexDirection: 'column', gap: 16 }}>
      {error ? <div className="error-banner">{error}</div> : null}
      {feedback ? (
        <div className="card" style={{ borderColor: 'var(--success)', color: 'var(--success)', fontWeight: 500 }}>
          {feedback}
        </div>
      ) : null}

      <div className="card">
        <div className="card-header"><h3 className="card-title">AI & Search Providers</h3></div>
        {!providers.length ? (
          <EmptyState message="Loading providers..." />
        ) : (
          <div className="table-wrap">
            <table>
              <thead>
                <tr>
                  <th>Provider</th>
                  <th>Category</th>
                  <th>Status</th>
                  <th>Masked Key</th>
                  <th>Model</th>
                  <th>Requests (OK / Fail / 429)</th>
                  <th>Last Health</th>
                  <th>Actions</th>
                </tr>
              </thead>
              <tbody>
                {providers.map((p) => (
                  <tr key={p.id}>
                    <td><strong>{p.name}</strong></td>
                    <td>{p.category}</td>
                    <td>
                      <span className={`badge ${p.configured ? 'badge-success' : 'badge-warning'}`}>
                        {p.configured ? 'Configured' : 'Not Configured'}
                      </span>
                    </td>
                    <td><code>{p.masked_key || (p.key_source === 'public_no_key' ? 'No key needed' : '—')}</code></td>
                    <td><code>{p.current_model}</code></td>
                    <td>{p.total_requests} ({p.successful_requests} / {p.failed_requests} / {p.rate_limit_events})</td>
                    <td>{p.last_health ? `${p.last_health.message} (${fmtTime(p.last_health.checked_at)})` : 'Never'}</td>
                    <td>
                      <div className="toolbar">
                        <button
                          type="button"
                          className="btn btn-sm"
                          disabled={validatingId === p.id}
                          onClick={() => void validateProvider(p.id)}
                        >
                          {validatingId === p.id ? 'Validating...' : 'Validate'}
                        </button>
                        {admin?.role === 'super_admin' && ROTATABLE_PROVIDERS.has(p.id) ? (
                          <button
                            type="button"
                            className="btn btn-sm"
                            onClick={() => openRotateDialog(p)}
                          >
                            Rotate Key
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
      </div>

      {rotateProviderObj ? (
        <div className="modal-backdrop" role="dialog" aria-modal="true" aria-labelledby="rotate-key-title">
          <div className="modal-dialog">
            <div className="card-header">
              <h3 id="rotate-key-title" className="card-title">
                Rotate API Key — {rotateProviderObj.name}
              </h3>
              <button type="button" className="btn btn-sm" onClick={closeRotateDialog} disabled={isRotating}>
                Cancel
              </button>
            </div>

            <div style={{ fontSize: 13, color: 'var(--text-muted)', marginBottom: 14 }}>
              Current key: <code>{rotateProviderObj.masked_key || 'Not configured'}</code>
            </div>

            {modalError ? <div className="error-banner" style={{ marginBottom: 14 }}>{modalError}</div> : null}

            <form onSubmit={submitRotate} style={{ display: 'flex', flexDirection: 'column', gap: 12 }}>
              <div>
                <label htmlFor="rotate-api-key" style={{ display: 'block', fontSize: 12, fontWeight: 600, marginBottom: 6 }}>
                  Replacement API Key
                </label>
                <input
                  id="rotate-api-key"
                  className="input"
                  style={{ width: '100%' }}
                  type="password"
                  required
                  minLength={12}
                  disabled={isRotating}
                  placeholder="Enter replacement API key"
                  value={newKey}
                  onChange={(e) => setNewKey(e.target.value)}
                />
              </div>

              {admin?.mfa_enabled ? (
                <div>
                  <label htmlFor="rotate-mfa-code" style={{ display: 'block', fontSize: 12, fontWeight: 600, marginBottom: 6 }}>
                    Authenticator MFA Code (6 digits)
                  </label>
                  <input
                    id="rotate-mfa-code"
                    className="input"
                    style={{ width: '100%' }}
                    type="text"
                    required
                    disabled={isRotating}
                    placeholder="123456"
                    value={mfaCode}
                    onChange={(e) => setMfaCode(e.target.value)}
                  />
                </div>
              ) : null}

              <div className="toolbar" style={{ justifyContent: 'flex-end', marginTop: 6 }}>
                <button type="button" className="btn" onClick={closeRotateDialog} disabled={isRotating}>
                  Cancel
                </button>
                <button type="submit" className="btn btn-primary" disabled={isRotating}>
                  {isRotating ? 'Rotating Key...' : 'Confirm & Rotate Key'}
                </button>
              </div>
            </form>
          </div>
        </div>
      ) : null}
    </div>
  );
};
