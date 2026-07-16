from pathlib import Path

import pytest

from portal_doc_pipeline.browser.session import open_session
from portal_doc_pipeline.config.models import (
    AuthenticationConfig,
    AuthStrategy,
    BrowserConfig,
    ClientConfig,
    ClientIdentity,
    EnvironmentConfig,
)
from portal_doc_pipeline.inventory.models import SelectorDefinition


def _browser_config(browser_launch_kwargs) -> BrowserConfig:
    return BrowserConfig(
        headless=True,
        timeout_ms=3000,
        extra_chromium_args=browser_launch_kwargs["extra_chromium_args"],
        executable_path=browser_launch_kwargs["executable_path"],
    )


def test_password_form_login_succeeds(fake_portal_base_url, browser_launch_kwargs, monkeypatch):
    monkeypatch.setenv("FAKE_PORTAL_USERNAME", "demo")
    monkeypatch.setenv("FAKE_PORTAL_PASSWORD", "demo123")
    config = ClientConfig(
        client=ClientIdentity(id="fake", name="Fake Portal"),
        environment=EnvironmentConfig(name="test", base_url=fake_portal_base_url),
        authentication=AuthenticationConfig(
            strategy=AuthStrategy.PASSWORD_FORM,
            login_url="/login.html",
            username_env="FAKE_PORTAL_USERNAME",
            password_env="FAKE_PORTAL_PASSWORD",
            username_selector=SelectorDefinition(css="#username"),
            password_selector=SelectorDefinition(css="#password"),
            submit_selector=SelectorDefinition(id="login-submit"),
            success_selector=SelectorDefinition(id="dashboard-heading"),
        ),
        browser=_browser_config(browser_launch_kwargs),
    )
    with open_session(config) as session:
        assert session.page.locator("#dashboard-heading").inner_text() == "Dashboard"


def test_password_form_login_wrong_credentials_never_reaches_dashboard(
    fake_portal_base_url, browser_launch_kwargs, monkeypatch
):
    monkeypatch.setenv("FAKE_PORTAL_USERNAME", "demo")
    monkeypatch.setenv("FAKE_PORTAL_PASSWORD", "wrong-password")
    config = ClientConfig(
        client=ClientIdentity(id="fake", name="Fake Portal"),
        environment=EnvironmentConfig(name="test", base_url=fake_portal_base_url),
        authentication=AuthenticationConfig(
            strategy=AuthStrategy.PASSWORD_FORM,
            login_url="/login.html",
            username_env="FAKE_PORTAL_USERNAME",
            password_env="FAKE_PORTAL_PASSWORD",
            username_selector=SelectorDefinition(css="#username"),
            password_selector=SelectorDefinition(css="#password"),
            submit_selector=SelectorDefinition(id="login-submit"),
            success_selector=SelectorDefinition(id="dashboard-heading"),
        ),
        browser=_browser_config(browser_launch_kwargs),
    )
    with pytest.raises(Exception):
        with open_session(config):
            pass


def test_storage_state_is_saved_and_reused(fake_portal_base_url, browser_launch_kwargs, monkeypatch, tmp_path):
    monkeypatch.setenv("FAKE_PORTAL_USERNAME", "demo")
    monkeypatch.setenv("FAKE_PORTAL_PASSWORD", "demo123")
    storage_state_path = tmp_path / "storage_state.json"

    login_config = ClientConfig(
        client=ClientIdentity(id="fake", name="Fake Portal"),
        environment=EnvironmentConfig(name="test", base_url=fake_portal_base_url),
        authentication=AuthenticationConfig(
            strategy=AuthStrategy.PASSWORD_FORM,
            login_url="/login.html",
            username_env="FAKE_PORTAL_USERNAME",
            password_env="FAKE_PORTAL_PASSWORD",
            username_selector=SelectorDefinition(css="#username"),
            password_selector=SelectorDefinition(css="#password"),
            submit_selector=SelectorDefinition(id="login-submit"),
            success_selector=SelectorDefinition(id="dashboard-heading"),
        ),
        browser=_browser_config(browser_launch_kwargs),
    )
    with open_session(login_config) as session:
        session.save_storage_state(str(storage_state_path))

    assert storage_state_path.exists()

    reuse_config = ClientConfig(
        client=ClientIdentity(id="fake", name="Fake Portal"),
        environment=EnvironmentConfig(name="test", base_url=f"{fake_portal_base_url}/dashboard.html"),
        authentication=AuthenticationConfig(
            strategy=AuthStrategy.STORAGE_STATE,
            storage_state_path=str(storage_state_path),
            success_selector=SelectorDefinition(id="dashboard-heading"),
        ),
        browser=_browser_config(browser_launch_kwargs),
    )
    with open_session(reuse_config) as session:
        # Navigated straight to the base URL (dashboard-equivalent) without touching
        # the login form -- the saved localStorage flag satisfies dashboard.html's
        # own auth check.
        assert "login.html" not in session.page.url
        assert session.page.locator("#dashboard-heading").inner_text() == "Dashboard"
