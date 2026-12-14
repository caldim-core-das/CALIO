import React, { useEffect, useState } from 'react';
import { useAuth } from '../../context/AuthContext';
import { apiFetch, ApiError } from '../../services/api/client';

export const SettingsPage: React.FC = () => {
  const { admin, refreshMe } = useAuth();
  const [currency, setCurrency] = useState('USD');
  const [rate, setRate] = useState('84.0');
  const [retention, setRetention] = useState('90');
  const [saved, setSaved] = useState<string | null>(null);

  const [mfaSecret, setMfaSecret] = useState<string | null>(null);
  const [mfaUri, setMfaUri] = useState<string | null>(null);
  const [totpCode, setTotpCode] = useState('');
  const [recoveryCodes, setRecoveryCodes] = useState<string[]>([]);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    void apiFetch<{ display_currency: string; usd_to_inr_rate: number; retention_days: number }>('/api/v1/admin/settings')
      .then((s) => {
        setCurrency(s.display_currency);
        setRate(String(s.usd_to_inr_rate));
        setRetention(String(s.retention_days));
      });
  }, []);

  const saveSettings = async (e: React.FormEvent) => {
    e.preventDefault();
    setSaved(null);
    setError(null);
    try {
      await apiFetch('/api/v1/admin/settings', {
        method: 'PUT',
        body: JSON.stringify({
          display_currency: currency,
          usd_to_inr_rate: Number(rate),
          retention_days: Number(retention),
        }),
      });
      setSaved('Platform settings updated.');
    } catch (err) {
      setError(err instanceof ApiError ? err.message : 'Save failed');
    }
  };

  const startMfa = async () => {
    setError(null);
    const res = await apiFetch<{ secret: string; otpauth_uri: string }>('/api/v1/admin/auth/mfa/setup', { method: 'POST' });
    setMfaSecret(res.secret);
    setMfaUri(res.otpauth_uri);
  };

  const verifyMfa = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!mfaSecret) return;
    setError(null);
    try {
      const res = await apiFetch<{ recovery_codes: string[] }>('/api/v1/admin/auth/mfa/verify', {
        method: 'POST',
        body: JSON.stringify({ secret: mfaSecret, code: totpCode.trim() }),
      });
      setRecoveryCodes(res.recovery_codes);
      setMfaSecret(null);
      setMfaUri(null);
      setTotpCode('');
      await refreshMe();
    } catch (err) {
      setError(err instanceof ApiError ? err.message : 'MFA verification failed');
    }
  };

  return (
    <div style={{ display: 'flex', flexDirection: 'column', gap: 16 }}>
      {error ? <div className="error-banner">{error}</div> : null}
      {saved ? <div className="card" style={{ borderColor: 'var(--success)', color: 'var(--success)' }}>{saved}</div> : null}

      <div className="card">
        <div className="card-header"><h3 className="card-title">Cost Currency & Data Retention</h3></div>
        <form onSubmit={saveSettings} className="toolbar">
          <select className="select" value={currency} onChange={(e) => setCurrency(e.target.value)}>
            <option value="USD">USD ($)</option>
            <option value="INR">INR (₹)</option>
          </select>
          <input className="input" type="number" step="0.01" value={rate} onChange={(e) => setRate(e.target.value)} placeholder="INR per 1 USD" />
          <input className="input" type="number" min={7} max={3650} value={retention} onChange={(e) => setRetention(e.target.value)} placeholder="Retention days" />
          <button className="btn btn-primary" type="submit">Save Settings</button>
        </form>
      </div>

      <div className="card">
        <div className="card-header">
          <h3 className="card-title">Administrator Two-Factor Authentication (TOTP MFA)</h3>
          <span className={`badge ${admin?.mfa_enabled ? 'badge-success' : 'badge-warning'}`}>
            {admin?.mfa_enabled ? 'MFA Enabled' : 'Not Enrolled'}
          </span>
        </div>

        {!mfaSecret && !recoveryCodes.length ? (
          <button className="btn btn-primary" onClick={() => void startMfa()}>
            {admin?.mfa_enabled ? 'Re-enroll TOTP MFA' : 'Enable TOTP MFA'}
          </button>
        ) : null}

        {mfaSecret ? (
          <div style={{ display: 'flex', flexDirection: 'column', gap: 12 }}>
            <div style={{ fontSize: 13 }}>Add this TOTP secret to Google Authenticator / 1Password / Authy:</div>
            <code style={{ padding: 10, background: 'var(--surface-alt)', borderRadius: 8 }}>{mfaSecret}</code>
            {mfaUri ? <div style={{ fontSize: 11.5, color: 'var(--text-muted)', wordBreak: 'break-all' }}>URI: {mfaUri}</div> : null}
            <form onSubmit={verifyMfa} className="toolbar">
              <input className="input" required placeholder="Enter 6-digit code" value={totpCode} onChange={(e) => setTotpCode(e.target.value)} />
              <button className="btn btn-primary" type="submit">Verify & Activate MFA</button>
            </form>
          </div>
        ) : null}

        {recoveryCodes.length ? (
          <div style={{ marginTop: 12 }}>
            <div style={{ fontWeight: 600, marginBottom: 8 }}>Save these one-time recovery codes securely (shown once):</div>
            <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(120px, 1fr))', gap: 8 }}>
              {recoveryCodes.map((c) => (
                <code key={c} style={{ padding: 8, background: 'var(--surface-alt)', borderRadius: 6, textAlign: 'center' }}>{c}</code>
              ))}
            </div>
          </div>
        ) : null}
      </div>
    </div>
  );
};
