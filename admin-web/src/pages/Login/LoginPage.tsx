import React, { useState } from 'react';
import { useAuth } from '../../context/AuthContext';
import { ApiError } from '../../services/api/client';

export const LoginPage: React.FC = () => {
  const { login } = useAuth();
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [mfaRequired, setMfaRequired] = useState(false);
  const [mfaCode, setMfaCode] = useState('');
  const [useRecovery, setUseRecovery] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [submitting, setSubmitting] = useState(false);

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    setError(null);
    setSubmitting(true);
    try {
      const res = await login(
        email.trim(),
        password,
        mfaRequired && !useRecovery ? mfaCode.trim() : undefined,
        mfaRequired && useRecovery ? mfaCode.trim() : undefined
      );
      if (res.mfaRequired) {
        setMfaRequired(true);
      }
    } catch (err) {
      setError(err instanceof ApiError ? err.message : 'Unable to sign in.');
    } finally {
      setSubmitting(false);
    }
  };

  return (
    <div className="login-page">
      <div className="login-card">
        <div style={{ display: 'flex', flexDirection: 'column', alignItems: 'center', marginBottom: 24 }}>
          <img
            src="/admin/assets/calio_lockup.png"
            alt="CALIO"
            style={{ height: 48, objectFit: 'contain', marginBottom: 6 }}
            onError={(e) => {
              (e.currentTarget as HTMLImageElement).style.display = 'none';
            }}
          />
          <div style={{ fontSize: 12, color: 'var(--text-muted)', fontWeight: 600, letterSpacing: '0.06em' }}>
            COMMAND CENTER — ENTERPRISE ADMIN
          </div>
        </div>

        {error ? <div className="error-banner" style={{ marginBottom: 16 }}>{error}</div> : null}

        <form onSubmit={handleSubmit} style={{ display: 'flex', flexDirection: 'column', gap: 14 }}>
          <div>
            <label htmlFor="admin-email" style={{ display: 'block', fontSize: 12, fontWeight: 600, marginBottom: 6 }}>
              Administrator Email
            </label>
            <input
              id="admin-email"
              className="input"
              style={{ width: '100%' }}
              type="email"
              required
              disabled={mfaRequired}
              value={email}
              onChange={(e) => setEmail(e.target.value)}
              placeholder="admin@calio.internal"
            />
          </div>

          <div>
            <label htmlFor="admin-password" style={{ display: 'block', fontSize: 12, fontWeight: 600, marginBottom: 6 }}>
              Password
            </label>
            <input
              id="admin-password"
              className="input"
              style={{ width: '100%' }}
              type="password"
              required
              disabled={mfaRequired}
              value={password}
              onChange={(e) => setPassword(e.target.value)}
            />
          </div>

          {mfaRequired ? (
            <div>
              <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginBottom: 6 }}>
                <label htmlFor="admin-mfa" style={{ fontSize: 12, fontWeight: 600 }}>
                  {useRecovery ? 'Recovery Code' : 'Authenticator 6-digit Code'}
                </label>
                <button
                  type="button"
                  onClick={() => {
                    setUseRecovery(!useRecovery);
                    setMfaCode('');
                  }}
                  style={{ background: 'none', border: 'none', color: 'var(--accent)', fontSize: 12, cursor: 'pointer', padding: 0 }}
                >
                  {useRecovery ? 'Use TOTP code' : 'Use recovery code'}
                </button>
              </div>
              <input
                id="admin-mfa"
                className="input"
                style={{ width: '100%' }}
                type="text"
                required
                value={mfaCode}
                onChange={(e) => setMfaCode(e.target.value)}
                placeholder={useRecovery ? 'XXXX-XXXX' : '123456'}
              />
            </div>
          ) : null}

          <button className="btn btn-primary" type="submit" disabled={submitting} style={{ marginTop: 6, padding: '11px 16px' }}>
            {submitting ? 'Authenticating...' : mfaRequired ? 'Verify & Sign In' : 'Sign In'}
          </button>
        </form>

        <div style={{ marginTop: 24, display: 'flex', flexDirection: 'column', alignItems: 'center', gap: 4 }}>
          <span style={{ fontSize: 11, color: 'var(--text-muted)' }}>Powered by</span>
          <img
            src="/admin/assets/caldim_logo.png"
            alt="CALDIM"
            style={{ height: 28, objectFit: 'contain' }}
            onError={(e) => {
              (e.currentTarget as HTMLImageElement).style.display = 'none';
            }}
          />
        </div>
      </div>
    </div>
  );
};
