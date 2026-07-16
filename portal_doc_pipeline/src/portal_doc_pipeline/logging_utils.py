"""Structured logging for pipeline runs.

Every log record carries a fixed set of structured fields (step, client, page_id,
interaction_id, url, attempt, elapsed_ms, result, error_category) in addition to the
human-readable message, and is emitted both to the console and to a per-run JSON-lines
log file. Secrets (passwords, tokens, cookies, authorization headers) must never be
passed as field values -- callers are responsible for keeping them out of ``extra``.
"""

from __future__ import annotations

import json
import logging
from pathlib import Path
from typing import Any

_STRUCTURED_FIELDS = (
    "step",
    "client",
    "page_id",
    "interaction_id",
    "url",
    "attempt",
    "elapsed_ms",
    "result",
    "error_category",
)

_REDACT_KEYS = {"password", "token", "authorization", "cookie", "cookies", "secret"}


class _JsonLinesFormatter(logging.Formatter):
    def format(self, record: logging.LogRecord) -> str:
        payload: dict[str, Any] = {
            "timestamp": self.formatTime(record, "%Y-%m-%dT%H:%M:%S%z"),
            "level": record.levelname,
            "message": record.getMessage(),
        }
        for field in _STRUCTURED_FIELDS:
            value = getattr(record, field, None)
            if value is not None:
                payload[field] = value
        return json.dumps(payload, default=str)


class _RedactingFilter(logging.Filter):
    def filter(self, record: logging.LogRecord) -> bool:
        for key in _REDACT_KEYS:
            if hasattr(record, key):
                setattr(record, key, "***redacted***")
        return True


def configure_logging(log_dir: Path, *, console_level: int = logging.INFO) -> logging.Logger:
    """Configure the ``portal_doc_pipeline`` logger to write console + JSON-lines file output."""
    log_dir.mkdir(parents=True, exist_ok=True)
    logger = logging.getLogger("portal_doc_pipeline")
    logger.setLevel(logging.DEBUG)
    logger.handlers.clear()
    logger.addFilter(_RedactingFilter())

    console_handler = logging.StreamHandler()
    console_handler.setLevel(console_level)
    console_handler.setFormatter(logging.Formatter("%(asctime)s %(levelname)s %(message)s"))
    logger.addHandler(console_handler)

    file_handler = logging.FileHandler(log_dir / "pipeline.log", encoding="utf-8")
    file_handler.setLevel(logging.DEBUG)
    file_handler.setFormatter(_JsonLinesFormatter())
    logger.addHandler(file_handler)

    logger.propagate = False
    return logger


def log_step(
    logger: logging.Logger,
    message: str,
    *,
    step: str,
    client: str | None = None,
    page_id: str | None = None,
    interaction_id: str | None = None,
    url: str | None = None,
    attempt: int | None = None,
    elapsed_ms: float | None = None,
    result: str | None = None,
    error_category: str | None = None,
    level: int = logging.INFO,
) -> None:
    """Emit a structured log line. Prefer this over calling ``logger.log`` directly."""
    logger.log(
        level,
        message,
        extra={
            "step": step,
            "client": client,
            "page_id": page_id,
            "interaction_id": interaction_id,
            "url": url,
            "attempt": attempt,
            "elapsed_ms": elapsed_ms,
            "result": result,
            "error_category": error_category,
        },
    )
