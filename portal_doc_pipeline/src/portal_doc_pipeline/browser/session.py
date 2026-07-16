"""Browser session management: one Playwright context per pipeline run, reused across
every page and interaction so authentication only happens once.
"""

from __future__ import annotations

import logging
from contextlib import contextmanager
from pathlib import Path
from typing import Iterator

from playwright.sync_api import Browser, BrowserContext, Page, sync_playwright

from portal_doc_pipeline.auth.strategies import get_strategy
from portal_doc_pipeline.config.models import AuthStrategy, ClientConfig
from portal_doc_pipeline.logging_utils import log_step

logger = logging.getLogger("portal_doc_pipeline")


class PortalSession:
    """An authenticated browser context for one client, plus the page used to drive it."""

    def __init__(self, browser: Browser, context: BrowserContext, page: Page, config: ClientConfig):
        self.browser = browser
        self.context = context
        self.page = page
        self.config = config

    def save_storage_state(self, path: str) -> None:
        Path(path).parent.mkdir(parents=True, exist_ok=True)
        self.context.storage_state(path=path)
        log_step(logger, "Saved storage state", step="auth", result="success")


@contextmanager
def open_session(config: ClientConfig) -> Iterator[PortalSession]:
    """Launch Chromium, create a context (loading storage state if configured and
    present), authenticate, and yield a ready-to-use PortalSession. Tears down the
    browser on exit regardless of success/failure.
    """
    auth = config.authentication
    storage_state_path = None
    if auth.strategy == AuthStrategy.STORAGE_STATE and auth.storage_state_path:
        candidate = Path(auth.storage_state_path)
        if candidate.exists():
            storage_state_path = str(candidate)

    with sync_playwright() as playwright:
        browser = playwright.chromium.launch(
            headless=config.browser.headless,
            args=config.browser.extra_chromium_args,
            executable_path=config.browser.executable_path,
        )
        try:
            context = browser.new_context(
                viewport={
                    "width": config.browser.viewport.width,
                    "height": config.browser.viewport.height,
                },
                device_scale_factor=config.browser.device_scale_factor,
                locale=config.browser.locale,
                timezone_id=config.browser.timezone_id,
                storage_state=storage_state_path,
            )
            context.set_default_timeout(config.browser.timeout_ms)
            page = context.new_page()
            try:
                strategy = get_strategy(auth.strategy)
                log_step(
                    logger,
                    f"Authenticating via {auth.strategy.value}",
                    step="auth",
                    client=config.client.id,
                )
                strategy.authenticate(page, auth, context, config.environment.base_url)

                if (
                    auth.strategy in (AuthStrategy.MANUAL_CHECKPOINT, AuthStrategy.SSO_MANUAL)
                    and auth.save_storage_state_after_manual_login
                    and auth.storage_state_path
                ):
                    context.storage_state(path=auth.storage_state_path)
                    log_step(
                        logger,
                        f"Saved storage state to {auth.storage_state_path} for reuse",
                        step="auth",
                        result="success",
                    )

                yield PortalSession(browser, context, page, config)
            finally:
                context.close()
        finally:
            browser.close()
