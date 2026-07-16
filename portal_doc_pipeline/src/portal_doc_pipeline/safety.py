"""Blocklist of terms that must never be auto-clicked without an explicit, visible
human override. Used by discovery (phase 2+) and enforced again here, defensively, at
interaction-execution time so a hand-edited inventory can't silently reintroduce a
destructive action.
"""

from __future__ import annotations

DEFAULT_BLOCKED_TERMS = [
    "delete",
    "remove",
    "submit",
    "send",
    "approve",
    "reject",
    "purchase",
    "pay",
    "save",
    "update",
    "create",
    "invite",
    "publish",
    "logout",
    "log out",
    "sign out",
]


def matches_blocklist(text: str, extra_blocked_terms: list[str] | None = None) -> str | None:
    """Return the matched blocked term if ``text`` looks destructive, else None."""
    haystack = text.strip().lower()
    if not haystack:
        return None
    for term in [*DEFAULT_BLOCKED_TERMS, *(extra_blocked_terms or [])]:
        if term in haystack:
            return term
    return None


class BlockedInteractionError(RuntimeError):
    """Raised when an interaction's name/text matches the safety blocklist and has not
    been explicitly overridden by a human (``override_blocklist: true`` in the
    approved inventory).
    """
