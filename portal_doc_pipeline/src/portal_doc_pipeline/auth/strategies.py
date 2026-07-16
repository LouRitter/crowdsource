"""Authentication strategies.

Each strategy implements ``authenticate(page, config, context)`` and is responsible for
leaving ``page`` on an authenticated view of the portal when it returns. Strategies must
never attempt to bypass MFA, CAPTCHA, or other access controls -- where a human step is
required, the strategy pauses and waits for the operator.
"""

from __future__ import annotations

import logging
from abc import ABC, abstractmethod
from pathlib import Path

from playwright.sync_api import BrowserContext, Page

from portal_doc_pipeline.browser import selectors
from portal_doc_pipeline.config.loader import resolve_password, resolve_username
from portal_doc_pipeline.config.models import AuthenticationConfig, AuthStrategy
from portal_doc_pipeline.logging_utils import log_step

logger = logging.getLogger("portal_doc_pipeline")


class AuthenticationError(RuntimeError):
    """Raised when a strategy cannot establish an authenticated session."""


class AuthStrategyBase(ABC):
    @abstractmethod
    def authenticate(
        self, page: Page, config: AuthenticationConfig, context: BrowserContext, base_url: str
    ) -> None: ...


class PasswordFormStrategy(AuthStrategyBase):
    """Fill a standard username/password form and submit it."""

    def authenticate(
        self, page: Page, config: AuthenticationConfig, context: BrowserContext, base_url: str
    ) -> None:
        if not (config.login_url and config.username_selector and config.password_selector):
            raise AuthenticationError(
                "password_form strategy requires login_url, username_selector, "
                "and password_selector to be configured"
            )
        username = resolve_username(config)
        password = resolve_password(config)

        log_step(logger, "Navigating to login page", step="auth", url=config.login_url)
        page.goto(_absolute(base_url, config.login_url))

        selectors.resolve(page, config.username_selector).fill(username)
        selectors.resolve(page, config.password_selector).fill(password)

        if config.submit_selector:
            selectors.resolve(page, config.submit_selector).click()
        else:
            page.keyboard.press("Enter")

        if config.success_selector:
            selectors.resolve(page, config.success_selector).wait_for(state="visible")
        log_step(logger, "Password form login succeeded", step="auth", result="success")


class ManualCheckpointStrategy(AuthStrategyBase):
    """Pause and let the operator complete login (and any MFA/CAPTCHA) by hand."""

    def authenticate(
        self, page: Page, config: AuthenticationConfig, context: BrowserContext, base_url: str
    ) -> None:
        target = _absolute(base_url, config.login_url) if config.login_url else base_url
        page.goto(target)
        print(f"\n[manual checkpoint] {config.manual_prompt}")
        input()
        log_step(logger, "Manual checkpoint acknowledged by operator", step="auth", result="success")


class StorageStateStrategy(AuthStrategyBase):
    """Reuse a previously saved Playwright storage-state file; the context already
    carries it (see browser.session.create_context), so this strategy simply verifies
    the session is actually authenticated rather than performing a fresh login.
    """

    def authenticate(
        self, page: Page, config: AuthenticationConfig, context: BrowserContext, base_url: str
    ) -> None:
        if not config.storage_state_path or not Path(config.storage_state_path).exists():
            raise AuthenticationError(
                f"storage_state strategy requires an existing file at "
                f"'{config.storage_state_path}'. Run a strategy that saves storage "
                "state first (e.g. manual_checkpoint or password_form)."
            )
        page.goto(base_url)
        if config.success_selector:
            try:
                selectors.resolve(page, config.success_selector).wait_for(
                    state="visible", timeout=10_000
                )
            except Exception as exc:  # noqa: BLE001 - re-raised with actionable context
                raise AuthenticationError(
                    "storage_state session does not appear authenticated "
                    f"(success_selector not found): {exc}"
                ) from exc
        log_step(logger, "Reused storage state session", step="auth", result="success")


class SsoManualStrategy(AuthStrategyBase):
    """Navigate to the SSO login URL and let the operator complete the flow by hand."""

    def authenticate(
        self, page: Page, config: AuthenticationConfig, context: BrowserContext, base_url: str
    ) -> None:
        target = _absolute(base_url, config.login_url) if config.login_url else base_url
        page.goto(target)
        print(f"\n[manual SSO] {config.manual_prompt}")
        input()
        if config.success_selector:
            selectors.resolve(page, config.success_selector).wait_for(state="visible")
        log_step(logger, "Manual SSO login acknowledged by operator", step="auth", result="success")


_STRATEGIES: dict[AuthStrategy, AuthStrategyBase] = {
    AuthStrategy.PASSWORD_FORM: PasswordFormStrategy(),
    AuthStrategy.MANUAL_CHECKPOINT: ManualCheckpointStrategy(),
    AuthStrategy.STORAGE_STATE: StorageStateStrategy(),
    AuthStrategy.SSO_MANUAL: SsoManualStrategy(),
}


def get_strategy(strategy: AuthStrategy) -> AuthStrategyBase:
    return _STRATEGIES[strategy]


def _absolute(base_url: str, path_or_url: str) -> str:
    if path_or_url.startswith("http://") or path_or_url.startswith("https://"):
        return path_or_url
    return base_url.rstrip("/") + "/" + path_or_url.lstrip("/")
