import asyncio
from email.message import EmailMessage
import html
import logging
from pathlib import Path
import smtplib
import ssl
import time
import uuid
from typing import Optional

from ..config import settings

logger = logging.getLogger("siribot.email")


class EmailDeliveryError(Exception):
    """Raised when an email cannot be delivered via the configured adapter."""


def render_verification_email(
    *,
    recipient_name: str,
    otp_code: str,
    expires_minutes: int = 10,
) -> tuple[str, str, str]:
    """Returns (subject, plain_text_body, html_body) for CALIO email OTP verification."""
    safe_name = (recipient_name or "there").strip()
    html_name = html.escape(safe_name)
    html_code = html.escape(otp_code)

    subject = "Verify your CALIO account"
    text_body = (
        f"Hello {safe_name},\n\n"
        f"Your CALIO verification code is: {otp_code}\n\n"
        f"This code expires in {expires_minutes} minutes.\n"
        "For your security, never share this code with anyone. CALIO and CALDIM will never ask you for it.\n\n"
        "CALIO — AI Voice Assistant\n"
        "Powered by CALDIM\n"
    )
    html_body = f"""<!doctype html>
<html>
  <body style="margin:0;padding:24px;background:#f8fafc;font-family:Inter,Segoe UI,Arial,sans-serif;color:#0f172a;">
    <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="max-width:520px;margin:0 auto;background:#ffffff;border:1px solid #e2e8f0;border-radius:14px;overflow:hidden;">
      <tr>
        <td style="padding:24px 28px;background:#0b1120;color:#ffffff;">
          <div style="font-size:20px;font-weight:700;letter-spacing:0.06em;">CALIO</div>
          <div style="font-size:12px;color:#94a3b8;margin-top:2px;">AI Voice Assistant</div>
        </td>
      </tr>
      <tr>
        <td style="padding:28px;">
          <p style="margin:0 0 14px;font-size:15px;">Hello {html_name},</p>
          <p style="margin:0 0 18px;font-size:14px;line-height:1.5;color:#334155;">
            Enter the 6-digit verification code below to verify your email address and activate your CALIO account:
          </p>
          <div style="margin:20px 0;padding:16px;text-align:center;background:#f1f5f9;border-radius:10px;font-size:28px;font-weight:700;letter-spacing:0.28em;color:#0f172a;">
            {html_code}
          </div>
          <p style="margin:0 0 10px;font-size:13px;color:#475569;">
            This verification code expires in <strong>{expires_minutes} minutes</strong>.
          </p>
          <p style="margin:0;font-size:12.5px;color:#b91c1c;">
            Security notice: Never share this code with anyone. CALIO support will never ask for your verification code.
          </p>
        </td>
      </tr>
      <tr>
        <td style="padding:16px 28px;background:#f8fafc;border-top:1px solid #e2e8f0;font-size:12px;color:#64748b;text-align:center;">
          Powered by CALDIM
        </td>
      </tr>
    </table>
  </body>
</html>"""
    return subject, text_body, html_body


class EmailService:
    """Modular email delivery service supporting SMTP (STARTTLS/SSL) and local dev_file."""

    def __init__(self, dev_mail_dir: Optional[Path] = None):
        default_dir = Path(__file__).resolve().parent.parent.parent / "data" / "dev_mail"
        self._dev_mail_dir = dev_mail_dir or default_dir

    def _send_smtp_sync(
        self,
        *,
        to_email: str,
        subject: str,
        text_body: str,
        html_body: str,
    ) -> None:
        if not settings.SMTP_HOST or not settings.SMTP_FROM_EMAIL:
            raise EmailDeliveryError("SMTP is not configured on the server.")

        msg = EmailMessage()
        msg["Subject"] = subject
        msg["From"] = settings.SMTP_FROM_EMAIL
        msg["To"] = to_email
        msg.set_content(text_body)
        msg.add_alternative(html_body, subtype="html")

        ssl_context = ssl.create_default_context()
        port = int(settings.SMTP_PORT)

        try:
            if port == 465 or not settings.SMTP_USE_TLS:
                with smtplib.SMTP_SSL(settings.SMTP_HOST, port, context=ssl_context, timeout=12) as server:
                    if settings.SMTP_USERNAME:
                        server.login(settings.SMTP_USERNAME, settings.SMTP_PASSWORD)
                    server.send_message(msg)
            else:
                with smtplib.SMTP(settings.SMTP_HOST, port, timeout=12) as server:
                    server.ehlo()
                    server.starttls(context=ssl_context)
                    server.ehlo()
                    if settings.SMTP_USERNAME:
                        server.login(settings.SMTP_USERNAME, settings.SMTP_PASSWORD)
                    server.send_message(msg)
        except Exception as exc:
            logger.error("[EmailService] SMTP delivery failed: %s", type(exc).__name__)
            raise EmailDeliveryError(f"SMTP delivery failed ({type(exc).__name__}).") from exc

    def _write_dev_file(
        self,
        *,
        to_email: str,
        subject: str,
        text_body: str,
        html_body: str,
    ) -> Path:
        if settings.is_production:
            raise EmailDeliveryError("dev_file email adapter is forbidden in production.")
        self._dev_mail_dir.mkdir(parents=True, exist_ok=True)
        stamp = int(time.time())
        safe_addr = to_email.replace("@", "_at_").replace("/", "_")
        out_path = self._dev_mail_dir / f"{stamp}_{uuid.uuid4().hex[:8]}_{safe_addr}.txt"
        out_path.write_text(
            f"To: {to_email}\nSubject: {subject}\n\n{text_body}\n--- HTML ---\n{html_body}\n",
            encoding="utf-8",
        )
        return out_path

    async def send_verification_otp(
        self,
        *,
        to_email: str,
        recipient_name: str,
        otp_code: str,
        expires_minutes: int = 10,
    ) -> None:
        subject, text_body, html_body = render_verification_email(
            recipient_name=recipient_name,
            otp_code=otp_code,
            expires_minutes=expires_minutes,
        )
        mode = (settings.CALIO_EMAIL_MODE or "dev_file").strip().lower()
        if mode == "dev_file":
            if settings.is_production:
                raise EmailDeliveryError("dev_file email adapter cannot be used in production.")
            path = self._write_dev_file(
                to_email=to_email,
                subject=subject,
                text_body=text_body,
                html_body=html_body,
            )
            logger.info("[EmailService] Wrote local verification email to %s", path.name)
            return

        if mode == "smtp":
            await asyncio.to_thread(
                self._send_smtp_sync,
                to_email=to_email,
                subject=subject,
                text_body=text_body,
                html_body=html_body,
            )
            logger.info("[EmailService] Sent verification email via SMTP")
            return

        raise EmailDeliveryError(f"Unsupported CALIO_EMAIL_MODE '{mode}'.")


email_service = EmailService()
