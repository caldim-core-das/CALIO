# Google OAuth Authentication — Complete Audit & Implementation Report

**Project:** CALIO (`com.siribot.online_siribot` / `com.siribot.online_siribot.dev`)  
**Stack:** Flutter (Android) + FastAPI (Python) + SQLite (`calio_users.db`, `calio_analytics.db`, `tenant_memories.db`) + React/TypeScript (`admin-web/`)  
**Production Target:** `https://144.24.6.169`  
**Audit Date:** 2026-12-15  

---

## 1. Executive Summary

An end-to-end audit and hardening pass was completed across CALIO's native Google OAuth authentication (`google_sign_in ^7.2.0` on Android + `google-auth` ID-token verification on FastAPI).

- **Local Development:** Verified with both mocked automated suites (`80` backend tests passed, `508` Flutter tests passed, `1` admin-web Vitest suite passed) **and** real Google account authentication on a physical Android device (`10BD6Q25ZB000T3`, `com.siribot.online_siribot.dev`) against local FastAPI (`http://127.0.0.1:8000`).
- **Production Deployment:** **NO-GO** until `GOOGLE_OAUTH_CLIENT_ID` is deployed to Oracle (`/home/ubuntu/CALIO/backend/.env`), the updated backend is rolled out, and the `1.0.5+6` release APK is built with `--dart-define=GOOGLE_SERVER_CLIENT_ID=...` and verified against `https://144.24.6.169`.

---

## 2. Existing Implementation Analysis

| Component | Purpose | Separation / Notes |
|---|---|---|
| `lib/features/integration/oauth/google_auth_service.dart` | Gmail inbox linking (`gmail.compose` scope) | Separate feature for email assistant; must remain independent of user login |
| `lib/core/services/google_identity_service.dart` | Native Google Sign-In (`openid`, `email`, `profile` ID token only) | Calls `GoogleSignIn.instance.initialize(serverClientId: ...)` once and `authenticate()` |
| `lib/core/services/auth_service.dart` | CALIO session management & Secure Android Keystore storage | Exchanges Google ID token for CALIO JWT + refresh token; never stores Google ID token as CALIO token |
| `lib/features/auth/presentation/screens/login_screen.dart` | Email/password + `Continue with Google` (`mode="login"`) | Rejects unregistered Google users (`404`) rather than auto-creating accounts |
| `lib/features/auth/presentation/screens/register_screen.dart` | Email/password + `Sign up with Google` (`mode="register"`) | Shows confirmation dialog with selected email before creating account |
| `backend/app/routers/auth.py` | `/api/v1/auth/google`, `/google/link`, `/google/unlink` | Verifies signature, `aud`, `iss`, `exp`, `sub`, `email`, `email_verified` via `google-auth` |
| `backend/app/services/user_auth_store.py` | SQLite WAL user & `user_identities` store | Enforces `(provider, provider_subject)` uniqueness and transactional creation/linking |
| `admin-web/` | CALIO Command Center (internal admins only) | Intentionally uses dedicated admin Argon2id + TOTP MFA; no public registration or OAuth |

---

## 3. Identified Missing Functionality & Gaps Found

1. **Missing Google Unlink Protection:** Users could link Google (`POST /api/v1/auth/google/link`), but had no `POST /api/v1/auth/google/unlink` endpoint with lockout prevention (blocking unlink when no password exists).
2. **Unconditional Auto-Linking on Existing Email:** `authenticate_with_google` previously auto-linked any matching email row without checking whether the existing account was already email-verified and Google-native (`@gmail.com` / verified Workspace `hd`).
3. **Registration Button Label:** `RegisterScreen` displayed `"Continue with Google"` instead of `"Sign up with Google"`.
4. **Incomplete Audit Coverage on Denied Google Logins:** `404` (`AccountNotFoundError`) and `403` (`PermissionError` for deactivated users) on `/api/v1/auth/google` were not logged to `admin_audit_logs`.

---

## 4. Security Findings & Severity

| ID | Finding | Severity | Resolution |
|---|---|---|---|
| SEC-1 | Unauthenticated auto-link of unverified/non-Google-native local email accounts | **High** | Restricted auto-link in `authenticate_with_google` to active accounts where `email_verified_at IS NOT NULL` AND `is_google_native` (`gmail.com`, `googlemail.com`, or verified `hd`); otherwise returns `409 account_link_required`. |
| SEC-2 | No safe unlink endpoint / potential lockout if unlinking sole auth method | **Medium** | Added `POST /api/v1/auth/google/unlink` which rejects Google-only accounts (`password_hash` starting with `!google_oauth_only:`) with `400`. |
| SEC-3 | Missing audit events on rejected Google sign-in attempts | **Low** | Added `user.google_login_not_found`, `user.google_auth_deactivated`, and `user.google_unlinked` audit events (no tokens or secrets logged). |
| SEC-4 | Client-supplied profile/email trust | **Verified Safe** | Backend extracts `sub`, `email`, `name`, `email_verified`, `hd` strictly from verified Google ID token claims. |
| SEC-5 | Dummy/guessable password for Google-only accounts | **Verified Safe** | Uses non-loginable `!google_oauth_only:<hex>` sentinel rejected by Argon2id `verify()`. |

---

## 5. Implemented Fixes

1. Added `UserAuthStore.unlink_google_identity` and `POST /api/v1/auth/google/unlink` with rate limiting and lockout prevention.
2. Tightened `UserAuthStore.authenticate_with_google` so existing accounts are only auto-linked when `is_active`, `email_verified_at IS NOT NULL`, and `is_google_native` (`@gmail.com` / `@googlemail.com` / verified `hd`); all other matching email cases return `409 account_link_required`.
3. Added `mode: Literal["login", "register", "auto"]` so Sign In (`mode="login"`) returns `404` for unregistered Google users and Sign Up (`mode="register"`) confirms with the user before creating an account.
4. Updated `RegisterScreen` button label to `"Sign up with Google"`.
5. Added audit logging for `user.google_login_not_found`, `user.google_auth_deactivated`, and `user.google_unlinked`.

---

## 6. Modified and Newly Created Files

- `backend/requirements.txt` *(modified)*
- `backend/app/config.py` *(modified)*
- `backend/.env.example` *(modified)*
- `backend/app/services/user_auth_store.py` *(modified)*
- `backend/app/routers/auth.py` *(modified)*
- `backend/tests/test_user_auth.py` *(modified)*
- `lib/core/services/google_identity_service.dart` *(created)*
- `lib/core/services/auth_service.dart` *(modified)*
- `lib/features/auth/presentation/widgets/google_continue_button.dart` *(created)*
- `lib/features/auth/presentation/screens/login_screen.dart` *(modified)*
- `lib/features/auth/presentation/screens/register_screen.dart` *(modified)*
- `test/auth_service_and_ui_test.dart` *(modified)*
- `docs/audit/GOOGLE_AUTH_AUDIT_AND_IMPLEMENTATION_REPORT.md` *(created)*

---

## 7. Database Migration Details

Idempotent SQLite WAL migration in `backend/app/services/user_auth_store.py` (`calio_users.db`):

```sql
CREATE TABLE IF NOT EXISTS user_identities (
    id TEXT PRIMARY KEY,
    user_id TEXT NOT NULL,
    provider TEXT NOT NULL,
    provider_subject TEXT NOT NULL,
    provider_email TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE,
    UNIQUE(provider, provider_subject)
);
CREATE INDEX IF NOT EXISTS idx_user_identities_user ON user_identities(user_id);
```

- Preserves all existing `users`, `refresh_sessions`, `email_verification_challenges`, `admin_accounts`, `admin_sessions`, and `tenant_memories.db` records.

---

## 8. Login and Registration Workflow Diagrams

```mermaid
flowchart LR
    A["LoginScreen: Continue with Google"] --> B["GoogleSignIn.authenticate() -> idToken"]
    B --> C["POST /api/v1/auth/google (mode=login)"]
    C --> D{"Verified Token & User Exists?"}
    D -- "No (404)" --> E["Show: Account does not exist"]
    D -- "Deactivated (403)" --> F["Show: Account deactivated"]
    D -- "Yes" --> G["Issue CALIO JWT + Refresh Token -> ListeningScreen"]
```

```mermaid
flowchart LR
    A["RegisterScreen: Sign up with Google"] --> B["GoogleSignIn.authenticate() -> idToken + email"]
    B --> C["Confirm Dialog: Create CALIO Account?"]
    C -- "Cancel" --> D["Abort (no backend call)"]
    C -- "Create Account" --> E["POST /api/v1/auth/google (mode=register)"]
    E --> F{"Gmail / Verified Workspace?"}
    F -- "Yes" --> G["Create verified user + user_identities -> ListeningScreen"]
    F -- "No (Non-Gmail)" --> H["Create unverified user + send OTP -> EmailVerificationScreen"]
```

---

## 9. Google Cloud Console Setup Instructions

- **Web Application OAuth Client ID (Backend Audience & `serverClientId`):**
  `459000628275-jfq68uca2gai3olk7okc28eoj3tu72dj.apps.googleusercontent.com`
- **Android Production Client:**
  - Package: `com.siribot.online_siribot`
  - SHA-1: `BF:35:AE:20:8D:99:68:95:C6:20:D5:DE:60:BE:15:15:94:AF:FC:35`
- **Android Debug Client:**
  - Package: `com.siribot.online_siribot.dev`
  - SHA-1: `2E:AF:3B:42:36:09:AC:6D:FD:7D:0B:B8:8A:35:FD:E5:42:9C:D5:EB`
- **OAuth Consent Screen:** External audience with `openid`, `email`, `profile` scopes (and Test Users configured while in Testing mode).

---

## 10. Environment Variable Requirements

- **Backend (`backend/.env`):**
  - `GOOGLE_OAUTH_CLIENT_ID=<Web Application OAuth Client ID>` (no Client Secret required for native ID-token verification).
- **Flutter Build (`--dart-define`):**
  - `--dart-define=GOOGLE_SERVER_CLIENT_ID=<Web Application OAuth Client ID>`

---

## 11. Automated Test Results

- **Backend (`pytest tests -q`):** `80 passed, 4 skipped` in `19.73s` *(mocked Google ID-token verifier)*.
- **Flutter Analyze (`flutter analyze`):** `No issues found!` (`6.9s`).
- **Flutter Tests (`flutter test -j 2`):** `508` passed (`00:51 +508: All tests passed!`) *(mocked `GoogleIdentityService` & HTTP server)*.
- **Admin Web (`npm test` & `npm run build`):** `1 passed`, `tsc -b` + `vite build` succeeded.

---

## 12. Real Google OAuth Verification Results

- **Local Development (`com.siribot.online_siribot.dev` -> `http://127.0.0.1:8000`):**
  - Verified with real Google accounts on physical device `10BD6Q25ZB000T3` (`POST /api/v1/auth/google -> 200 OK`, `POST /api/v1/auth/logout -> 200 OK`, `user_identities` rows created).
- **Production (`https://144.24.6.169`):** **Not yet tested** (production deployment not yet executed).

---

## 13. Remaining Limitations and Blockers

1. **Oracle Production Not Yet Updated:** `GOOGLE_OAUTH_CLIENT_ID` and the new backend endpoints have not yet been deployed to Oracle (`144.24.6.169`).
2. **Release APK (`1.0.5+6`) Not Yet Built/Tested:** Must be built with `--dart-define=GOOGLE_SERVER_CLIENT_ID=459000628275-jfq68uca2gai3olk7okc28eoj3tu72dj.apps.googleusercontent.com` after Oracle deployment.
3. **Google OAuth App Publishing Status:** While Google Cloud OAuth Consent Screen is in Testing mode, only added Test Users can sign in with Google.

---

## 14. Manual Verification Checklist

- [ ] Deploy commit with `google-auth` dependency and `GOOGLE_OAUTH_CLIENT_ID` to Oracle.
- [ ] Build release APK (`1.0.5+6`) with `--dart-define=GOOGLE_SERVER_CLIENT_ID=...` and verify signature.
- [ ] Test **Sign In -> Continue with Google** with an unregistered account -> `404` message shown.
- [ ] Test **Sign Up -> Sign up with Google** -> confirmation dialog appears -> Cancel aborts -> Confirm creates account and opens `ListeningScreen`.
- [ ] Test **Sign In -> Continue with Google** with the registered account -> opens `ListeningScreen`.
- [ ] Test **Logout** and verify Background Listening stops and session is revoked.

---

## 15. Feature Matrix

| Feature | Before Audit | After Implementation | Verification Status |
|---|---|---|---|
| Login with Google UI (`LoginScreen`) | Implemented (`Continue with Google`) | Implemented (`mode="login"`, `404` if unregistered) | Tested (Automated + Real Local Device) |
| Sign up with Google UI (`RegisterScreen`) | Label said `Continue with Google` | Updated to `Sign up with Google` + email confirm dialog | Tested (Automated) |
| Server-side ID token verification | Implemented (`google-auth`) | Verified (`aud`, `iss`, `exp`, `sub`, `email`, `email_verified`) | Tested (Automated + Real Local Device) |
| `user_identities` DB schema | Implemented | Preserved with `(provider, provider_subject)` unique index | Tested (Automated + Local DB) |
| Safe Account Linking | Auto-linked any matching email | Restricted auto-link to verified Google-native accounts; `409` otherwise + `/google/link` | Tested (Automated) |
| Google Unlink (`POST /api/v1/auth/google/unlink`) | **Missing** | Implemented with sole-auth-method lockout protection | Tested (Automated) |
| Google Auth Audit Logging | Partial | Added `not_found`, `deactivated`, and `unlinked` audit events | Tested (Automated) |
| Production Oracle & Release APK (`1.0.5+6`) | Pending | Pending deployment approval | **NO-GO** (until deployed & live-tested) |

---

## 16. Final Production Readiness Verdict

**NO-GO (for production until deployed & live-verified)** — Code and local automated + dev-device verification are complete; production deployment to Oracle and live `1.0.5+6` APK verification remain pending your approval.
