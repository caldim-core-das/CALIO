import { render, screen, fireEvent, waitFor } from '@testing-library/react';
import { describe, it, expect, vi, beforeEach } from 'vitest';
import { App } from '../app/App';

function jsonRes(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  });
}

describe('CALIO Admin Web', () => {
  beforeEach(() => {
    vi.restoreAllMocks();
  });

  it('covers login, invalid login, MFA, dashboard, users, providers, usage, costs, sessions, audit, responsive nav, and logout', async () => {
    let authed = false;
    let userActive = 1;
    let overviewError = false;
    let sessionRevoked: number | null = null;

    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      const url = String(input);
      if (url.endsWith('/api/v1/admin/auth/me')) {
        return authed
          ? jsonRes({ id: 'adm_1', name: 'Root Admin', email: 'admin@example.com', role: 'super_admin', mfa_enabled: true })
          : jsonRes({ detail: 'Unauthorized' }, 401);
      }
      if (url.endsWith('/api/v1/admin/auth/login')) {
        const body = JSON.parse(String(init?.body || '{}'));
        if (body.password === 'WrongPass') {
          return jsonRes({ detail: 'Invalid administrator email or password.' }, 401);
        }
        if (!body.mfa_code) {
          return jsonRes({ mfa_required: true, admin: { email: body.email, name: 'Root Admin' } });
        }
        authed = true;
        return jsonRes({
          mfa_required: false,
          csrf_token: 'csrf_123',
          admin: { id: 'adm_1', name: 'Root Admin', email: 'admin@example.com', role: 'super_admin', mfa_enabled: true },
        });
      }
      if (url.includes('/api/v1/admin/dashboard/overview')) {
        if (overviewError) return jsonRes({ detail: 'Simulated overview failure' }, 500);
        return jsonRes({
          kpis: {
            total_users: 4, active_users: 4, new_today: 1, new_month: 4, active_sessions: 3,
            api_requests_today: 12, api_requests_month: 50, successful_requests_today: 11, failed_requests_today: 1,
            rate_limit_429_today: 0, gemini_live_sessions: 5, total_voice_duration_seconds: 120,
            web_search_requests: 8, estimated_expenditure: null, currency: 'USD',
          },
          charts: { api_volume: [], provider_distribution: [], model_distribution: [], voice_over_time: [] },
        });
      }
      if (url.endsWith('/api/v1/admin/system/health')) {
        return jsonRes({ fastapi: 'ok', environment: 'development', tls_cert_present: false });
      }
      if (url.match(/\/api\/v1\/admin\/users\/acct_1\/status/)) {
        userActive = 0;
        return jsonRes({ user_id: 'acct_1', is_active: false });
      }
      if (url.endsWith('/api/v1/admin/users/acct_1')) {
        return jsonRes({
          user: { id: 'acct_1', name: 'Ravi', email: 'ravi@example.com', is_active: userActive },
          sessions: [], usage_by_model: [], voice: { sessions: 2 }, searches: { total: 1 }, audit_history: [],
        });
      }
      if (url.includes('/api/v1/admin/users')) {
        if (url.includes('search=nobody')) return jsonRes({ items: [], total: 0 });
        return jsonRes({
          items: [{
            id: 'acct_1', name: 'Ravi', email: 'ravi@example.com', is_active: userActive,
            created_at: 1700000000, updated_at: 1700000000, last_login_at: 1700000100,
            active_sessions: 1, total_api_requests: 10, voice_sessions: 2, voice_seconds: 45,
          }],
          total: 1,
        });
      }
      if (url.endsWith('/api/v1/admin/providers/groq/validate')) {
        return jsonRes({ provider: 'groq', healthy: true, message: 'OK', latency_ms: 42 });
      }
      if (url.endsWith('/api/v1/admin/providers/groq/rotate')) {
        const body = JSON.parse(String(init?.body || '{}'));
        if (body.mfa_code === '000000') {
          return jsonRes({ detail: 'Invalid MFA code.' }, 401);
        }
        return jsonRes({ rotated: true, provider: 'groq', masked_key: 'gsk_...9999' });
      }
      if (url.endsWith('/api/v1/admin/providers')) {
        return jsonRes([{
          id: 'groq', name: 'Groq Cloud LLM', category: 'LLM Reasoning', configured: true,
          masked_key: 'gsk_...1234', key_source: 'backend/.env', current_model: 'openai/gpt-oss-20b',
          total_requests: 10, successful_requests: 10, failed_requests: 0, rate_limit_events: 0,
          last_success_at: null, last_failure_at: null, last_health: null,
        }]);
      }
      if (url.includes('/api/v1/admin/usage/summary')) {
        return jsonRes({ total_requests: 10, successful: 9, failed: 1, rate_limit_429: 1, forbidden_403: 0, timeouts: 0, avg_latency_ms: 150, total_input_tokens: 500, total_output_tokens: 200 });
      }
      if (url.includes('/api/v1/admin/usage/providers')) return jsonRes([]);
      if (url.includes('/api/v1/admin/usage/events')) return jsonRes([]);
      if (url.includes('/api/v1/admin/costs/summary')) {
        return jsonRes({ currency: 'USD', estimated_total: null, status_message: 'Cost unavailable — pricing not configured.', priced_events: 0, unpriced_events: 10, daily: [] });
      }
      if (url.includes('/api/v1/admin/costs/breakdown')) return jsonRes({ currency: 'USD', items: [] });
      if (url.endsWith('/api/v1/admin/sessions/sess_u1/revoke')) {
        sessionRevoked = 1700000500;
        return jsonRes({ revoked: true, session_id: 'sess_u1' });
      }
      if (url.endsWith('/api/v1/admin/sessions')) {
        return jsonRes({
          admin_sessions: [],
          user_sessions: [{ id: 'sess_u1', email: 'ravi@example.com', created_at: 1700000000, last_used_at: 1700000100, expires_at: 9999999999, revoked_at: sessionRevoked }],
        });
      }
      if (url.includes('/api/v1/admin/audit-logs')) {
        return jsonRes([{ id: 'aud_1', admin_id: 'adm_1', action: 'admin.login', target_entity: 'adm_1', created_at: 1700000000, source_ip: '127.0.0.1', summary: 'Signed in', success: 1 }]);
      }
      if (url.endsWith('/api/v1/admin/auth/logout')) {
        authed = false;
        return jsonRes({ status: 'logged_out' });
      }
      return jsonRes({});
    });

    render(<App />);
    await waitFor(() => expect(screen.getByLabelText('Administrator Email')).toBeInTheDocument());

    fireEvent.change(screen.getByLabelText('Administrator Email'), { target: { value: 'admin@example.com' } });
    fireEvent.change(screen.getByLabelText('Password'), { target: { value: 'WrongPass' } });
    fireEvent.click(screen.getByRole('button', { name: 'Sign In' }));
    await waitFor(() => expect(screen.getByText('Invalid administrator email or password.')).toBeInTheDocument());

    fireEvent.change(screen.getByLabelText('Password'), { target: { value: 'CorrectPass!' } });
    fireEvent.click(screen.getByRole('button', { name: 'Sign In' }));
    await waitFor(() => expect(screen.getByLabelText('Authenticator 6-digit Code')).toBeInTheDocument());

    fireEvent.change(screen.getByLabelText('Authenticator 6-digit Code'), { target: { value: '123456' } });
    fireEvent.click(screen.getByRole('button', { name: 'Verify & Sign In' }));

    await waitFor(() => expect(screen.getByText('Total Registered Users')).toBeInTheDocument());
    expect(screen.getByText('Pricing not configured')).toBeInTheDocument();

    // Responsive sidebar collapse toggle
    fireEvent.click(screen.getByLabelText('Collapse Sidebar'));

    // Users module: search empty state, detail view, deactivate
    fireEvent.click(screen.getByRole('button', { name: 'User Management' }));
    await waitFor(() => expect(screen.getByText('ravi@example.com')).toBeInTheDocument());
    fireEvent.click(screen.getByRole('button', { name: 'View' }));
    await waitFor(() => expect(screen.getByText(/User Detail/i)).toBeInTheDocument());
    fireEvent.click(screen.getByRole('button', { name: 'Deactivate' }));
    await waitFor(() => expect(screen.getByText('Reactivate')).toBeInTheDocument());
    fireEvent.change(screen.getByPlaceholderText(/Search name/i), { target: { value: 'nobody' } });
    await waitFor(() => expect(screen.getByText('No matching user accounts found.')).toBeInTheDocument());

    // Providers module: masked key, validate health, and Rotate Key modal flow
    fireEvent.click(screen.getByRole('button', { name: 'API Providers' }));
    await waitFor(() => expect(screen.getByText('gsk_...1234')).toBeInTheDocument());
    fireEvent.click(screen.getByRole('button', { name: 'Validate' }));
    await waitFor(() => expect(screen.getByText(/groq: Healthy/i)).toBeInTheDocument());

    fireEvent.click(screen.getByRole('button', { name: 'Rotate Key' }));
    await waitFor(() => expect(screen.getByRole('dialog')).toBeInTheDocument());
    expect(screen.getByText(/Rotate API Key — Groq Cloud LLM/i)).toBeInTheDocument();
    fireEvent.change(screen.getByLabelText('Replacement API Key'), { target: { value: 'gsk_dummy_key_9999' } });
    fireEvent.change(screen.getByLabelText(/Authenticator MFA Code/i), { target: { value: '000000' } });
    fireEvent.click(screen.getByRole('button', { name: /Confirm & Rotate Key/i }));
    await waitFor(() => expect(screen.getByText('Invalid MFA code.')).toBeInTheDocument());

    fireEvent.change(screen.getByLabelText(/Authenticator MFA Code/i), { target: { value: '123456' } });
    fireEvent.click(screen.getByRole('button', { name: /Confirm & Rotate Key/i }));
    await waitFor(() => expect(screen.getByText(/Rotated Groq Cloud LLM API key successfully/i)).toBeInTheDocument());
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();

    // Usage & Costs modules
    fireEvent.click(screen.getByRole('button', { name: 'API Usage Analytics' }));
    await waitFor(() => expect(screen.getByText('Total Outgoing API Calls')).toBeInTheDocument());
    fireEvent.click(screen.getByRole('button', { name: 'Cost Analytics' }));
    await waitFor(() => expect(screen.getByText('Cost unavailable — pricing not configured.')).toBeInTheDocument());

    // Sessions module: revoke user session
    fireEvent.click(screen.getByRole('button', { name: 'Session Management' }));
    await waitFor(() => expect(screen.getByRole('button', { name: 'Revoke' })).toBeInTheDocument());
    fireEvent.click(screen.getByRole('button', { name: 'Revoke' }));
    await waitFor(() => expect(screen.getByText('Revoked')).toBeInTheDocument());

    // Audit Logs module
    fireEvent.click(screen.getByRole('button', { name: 'Audit Logs' }));
    await waitFor(() => expect(screen.getByText('admin.login')).toBeInTheDocument());

    // Dashboard error state
    overviewError = true;
    fireEvent.click(screen.getByRole('button', { name: 'Command Center' }));
    await waitFor(() => expect(screen.getByText('Simulated overview failure')).toBeInTheDocument());

    // Logout
    fireEvent.click(screen.getByRole('button', { name: /Logout/i }));
    await waitFor(() => expect(screen.getByLabelText('Administrator Email')).toBeInTheDocument());
  });
});
