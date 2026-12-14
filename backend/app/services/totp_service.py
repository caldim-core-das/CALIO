import base64
import hashlib
import hmac
import secrets
import struct
import time
from typing import List, Tuple
from urllib.parse import quote


def generate_totp_secret(num_bytes: int = 20) -> str:
    """Generates a random Base32-encoded TOTP secret (RFC 6238)."""
    raw = secrets.token_bytes(num_bytes)
    return base64.b32encode(raw).decode("ascii").rstrip("=")


def build_otpauth_uri(secret: str, account_email: str, issuer: str = "CALIO Admin") -> str:
    label = quote(f"{issuer}:{account_email}")
    return (
        f"otpauth://totp/{label}"
        f"?secret={secret}&issuer={quote(issuer)}&algorithm=SHA1&digits=6&period=30"
    )


def _hotp(secret: str, counter: int, digits: int = 6) -> str:
    padded = secret.strip().upper()
    rem = len(padded) % 8
    if rem:
        padded += "=" * (8 - rem)
    key = base64.b32decode(padded, casefold=True)
    msg = struct.pack(">Q", counter)
    digest = hmac.new(key, msg, hashlib.sha1).digest()
    offset = digest[-1] & 0x0F
    code_int = struct.unpack(">I", digest[offset : offset + 4])[0] & 0x7FFFFFFF
    return str(code_int % (10 ** digits)).zfill(digits)


def verify_totp_code(secret: str, code: str, window: int = 1, now: int | None = None) -> bool:
    clean = (code or "").strip().replace(" ", "")
    if not clean.isdigit() or len(clean) != 6:
        return False
    ts = int(now if now is not None else time.time())
    step = ts // 30
    for delta in range(-window, window + 1):
        expected = _hotp(secret, step + delta)
        if hmac.compare_digest(expected, clean):
            return True
    return False


def generate_recovery_codes(count: int = 8) -> Tuple[List[str], List[str]]:
    """Returns (plaintext_codes_for_one_time_display, sha256_hashed_codes_for_db)."""
    plain: List[str] = []
    hashed: List[str] = []
    for _ in range(count):
        part1 = secrets.token_hex(2).upper()
        part2 = secrets.token_hex(2).upper()
        code = f"{part1}-{part2}"
        plain.append(code)
        hashed.append(hash_recovery_code(code))
    return plain, hashed


def hash_recovery_code(code: str) -> str:
    normalized = (code or "").strip().upper()
    return hashlib.sha256(normalized.encode("utf-8")).hexdigest()
