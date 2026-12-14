export type NavSection =
  | 'overview'
  | 'users'
  | 'admins'
  | 'providers'
  | 'usage'
  | 'costs'
  | 'models'
  | 'voice'
  | 'search'
  | 'sessions'
  | 'system'
  | 'audit'
  | 'settings';

export interface AdminUser {
  id: string;
  name: string;
  email: string;
  role: 'super_admin' | 'admin' | 'support';
  mfa_enabled: boolean;
  last_login_at?: number | null;
  session_id?: string;
}

export interface OverviewResponse {
  kpis: {
    total_users: number;
    active_users: number;
    new_today: number;
    new_month: number;
    active_sessions: number;
    api_requests_today: number;
    api_requests_month: number;
    successful_requests_today: number;
    failed_requests_today: number;
    rate_limit_429_today: number;
    gemini_live_sessions: number;
    total_voice_duration_seconds: number;
    web_search_requests: number;
    estimated_expenditure: number | null;
    currency: 'USD' | 'INR';
  };
  charts: {
    api_volume: Array<{ day: string; requests: number; success: number; failed: number }>;
    provider_distribution: Array<{ provider: string; requests: number }>;
    model_distribution: Array<{ model: string; requests: number }>;
    voice_over_time: Array<{ day: string; sessions: number; duration_seconds: number }>;
  };
}

export interface EndUserRow {
  id: string;
  name: string;
  email: string;
  is_active: number;
  email_verified_at: number | null;
  created_at: number;
  updated_at: number;
  last_login_at: number | null;
  active_sessions: number;
  total_api_requests: number;
  voice_sessions: number;
  voice_seconds: number;
}

export interface ProviderSummary {
  id: string;
  name: string;
  category: string;
  configured: boolean;
  masked_key: string | null;
  key_source: string;
  current_model: string;
  total_requests: number;
  successful_requests: number;
  failed_requests: number;
  rate_limit_events: number;
  last_success_at: number | null;
  last_failure_at: number | null;
  last_health?: {
    healthy: number;
    latency_ms: number | null;
    status_code: number | null;
    message: string | null;
    checked_at: number;
  } | null;
}
