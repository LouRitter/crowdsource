from pathlib import Path

import pytest
import yaml
from pydantic import ValidationError

from portal_doc_pipeline.config.loader import load_client_config, resolve_credential
from portal_doc_pipeline.config.models import ClientConfig

EXAMPLE_CLIENT_YAML = Path(__file__).parent.parent / "clients" / "acme.example.yaml"


def test_example_client_config_loads():
    config = load_client_config(EXAMPLE_CLIENT_YAML)
    assert config.client.id == "acme"
    assert config.environment.base_url == "https://acme-staging.example.com"
    assert config.authentication.strategy.value == "password_form"
    assert config.browser.viewport.width == 1440


def test_base_url_trailing_slash_is_normalized():
    config = ClientConfig.model_validate(
        {
            "client": {"id": "acme", "name": "Acme"},
            "environment": {"name": "staging", "base_url": "https://acme.example.com/"},
            "authentication": {"strategy": "storage_state", "storage_state_path": ".auth/acme.json"},
        }
    )
    assert config.environment.base_url == "https://acme.example.com"


def test_unknown_top_level_field_is_rejected():
    raw = yaml.safe_load(EXAMPLE_CLIENT_YAML.read_text())
    raw["not_a_real_field"] = True
    with pytest.raises(ValidationError):
        ClientConfig.model_validate(raw)


def test_resolve_credential_missing_env_var_raises(monkeypatch):
    monkeypatch.delenv("DOES_NOT_EXIST_ENV_VAR", raising=False)
    with pytest.raises(ValueError, match="not set"):
        resolve_credential("DOES_NOT_EXIST_ENV_VAR", purpose="username")


def test_resolve_credential_reads_env_var(monkeypatch):
    monkeypatch.setenv("SOME_TEST_ENV_VAR", "secret-value")
    assert resolve_credential("SOME_TEST_ENV_VAR", purpose="username") == "secret-value"
