"""Load a ClientConfig from YAML and resolve credential environment variables.

Credentials never live in the committed YAML: ``AuthenticationConfig.username_env`` /
``password_env`` name an environment variable, resolved lazily only when a strategy
actually needs it (``password_form``). Missing variables raise a clear error rather
than silently proceeding with an empty credential.
"""

from __future__ import annotations

import os
from pathlib import Path

import yaml

from portal_doc_pipeline.config.models import AuthenticationConfig, ClientConfig


def load_client_config(path: Path) -> ClientConfig:
    with path.open("r", encoding="utf-8") as handle:
        raw = yaml.safe_load(handle) or {}
    return ClientConfig.model_validate(raw)


def resolve_credential(env_var_name: str | None, *, purpose: str) -> str:
    if not env_var_name:
        raise ValueError(f"No environment variable configured for {purpose}")
    value = os.environ.get(env_var_name)
    if value is None:
        raise ValueError(
            f"Environment variable '{env_var_name}' (for {purpose}) is not set. "
            "Credentials must be provided via environment variables or a secret manager, "
            "never committed to configuration files."
        )
    return value


def resolve_username(auth: AuthenticationConfig) -> str:
    return resolve_credential(auth.username_env, purpose="username")


def resolve_password(auth: AuthenticationConfig) -> str:
    return resolve_credential(auth.password_env, purpose="password")
