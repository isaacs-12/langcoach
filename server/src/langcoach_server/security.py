"""Invite codes, device tokens, and client-IP extraction."""

from __future__ import annotations

import hashlib
import ipaddress
import secrets

from starlette.requests import Request

TOKEN_PREFIX = "lc_"  # noqa: S105
SIGNUP_PREFIX = "o"
SIGNUP_LABEL = "Free"
CROCKFORD = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
CODE_LENGTH = 16  # 16 * 5 bits = 80 bits
_CONFUSABLES = str.maketrans({"O": "0", "I": "1", "L": "1"})


def sha256(value: str) -> str:
    return hashlib.sha256(value.encode()).hexdigest()


def new_token() -> str:
    return TOKEN_PREFIX + secrets.token_urlsafe(32)


def new_invite_id() -> str:
    return secrets.token_hex(4)


def new_signup_id() -> str:
    """Ids for open sign-ups: longer than invite ids, since there can be many more of them,
    and prefixed so they are easy to tell apart in usage reports."""
    return SIGNUP_PREFIX + secrets.token_hex(6)


def is_signup_id(invite_id: str) -> bool:
    """Invite ids are hex, so they never start with the sign-up prefix."""
    return invite_id.startswith(SIGNUP_PREFIX)


def new_invite_code() -> str:
    raw = "".join(secrets.choice(CROCKFORD) for _ in range(CODE_LENGTH))
    return "-".join(raw[i : i + 4] for i in range(0, CODE_LENGTH, 4))


def normalize_invite_code(code: str) -> str:
    """Case-insensitive, ignores separators, and folds Crockford look-alikes (O/I/L)."""
    return "".join(ch for ch in code.upper() if ch.isalnum()).translate(_CONFUSABLES)


def hash_invite_code(code: str) -> str:
    return sha256(normalize_invite_code(code))


def client_ip(request: Request, trusted_hops: int) -> str:
    """Rate-limit key for the caller.

    Each trusted proxy appends the address it saw to X-Forwarded-For, so with N trusted
    proxies the N-th entry from the right is the first one the client could not forge;
    everything to its left is client-controlled and ignored. IPv6 callers are bucketed by
    /64 because a single subscriber typically controls the whole prefix.
    """
    candidate = request.client.host if request.client else ""
    if trusted_hops > 0:
        hops = [
            hop.strip()
            for value in request.headers.getlist("x-forwarded-for")
            for hop in value.split(",")
            if hop.strip()
        ]
        if len(hops) >= trusted_hops:
            candidate = hops[-trusted_hops]
    try:
        address = ipaddress.ip_address(candidate)
    except ValueError:
        return "unknown"
    if isinstance(address, ipaddress.IPv6Address):
        if address.ipv4_mapped:
            return str(address.ipv4_mapped)
        return str(ipaddress.ip_network((address, 64), strict=False).network_address)
    return str(address)
