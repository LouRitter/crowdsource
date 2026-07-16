"""Executes a screenshot plan against an authenticated PortalSession: navigate, ready
each definition, stabilize the UI, capture, and (for interactions) reset afterward.
Retries failed captures up to a configurable count and writes debug artifacts
(screenshot + HTML) on final failure.
"""

from __future__ import annotations

import logging
import time
from pathlib import Path

from portal_doc_pipeline.browser.selectors import resolve
from portal_doc_pipeline.browser.session import PortalSession
from portal_doc_pipeline.browser.stabilize import (
    apply_stabilization,
    scroll_to_top,
    wait_for_fonts_and_images,
)
from portal_doc_pipeline.config.models import ScreenshotsConfig
from portal_doc_pipeline.inventory.models import ActionDefinition
from portal_doc_pipeline.logging_utils import log_step
from portal_doc_pipeline.manifest.models import ScreenshotDefinition, ScreenshotResult
from portal_doc_pipeline.safety import BlockedInteractionError, matches_blocklist

logger = logging.getLogger("portal_doc_pipeline")


def _perform_action(session: PortalSession, action: ActionDefinition) -> None:
    locator = resolve(session.page, action.selector)
    if action.type == "click":
        locator.click()
    elif action.type == "hover":
        locator.hover()
    elif action.type == "fill":
        locator.fill(action.value or "")
    elif action.type == "select_option":
        locator.select_option(action.value)
    elif action.type == "press":
        locator.press(action.value or "Enter")
    else:
        raise ValueError(f"Unsupported action type: {action.type}")


def _ready(session: PortalSession, definition: ScreenshotDefinition, screenshots_cfg: ScreenshotsConfig) -> None:
    session.page.wait_for_load_state("domcontentloaded")
    if definition.ready_selector:
        resolve(session.page, definition.ready_selector).wait_for(state="visible")
    else:
        try:
            session.page.wait_for_load_state("networkidle", timeout=5000)
        except Exception:  # noqa: BLE001 - networkidle is a hint, not a guarantee
            pass
    wait_for_fonts_and_images(session.page)
    apply_stabilization(
        session.page,
        disable_animations=screenshots_cfg.disable_animations,
        mask_selectors=definition.mask_selectors,
    )
    scroll_to_top(session.page)
    if screenshots_cfg.wait_after_ms:
        session.page.wait_for_timeout(screenshots_cfg.wait_after_ms)


def _save_debug_artifacts(session: PortalSession, debug_dir: Path, slug: str) -> tuple[str, str]:
    debug_dir.mkdir(parents=True, exist_ok=True)
    screenshot_path = debug_dir / f"{slug}.png"
    html_path = debug_dir / f"{slug}.html"
    try:
        session.page.screenshot(path=str(screenshot_path))
    except Exception:  # noqa: BLE001 - best effort debug capture
        pass
    try:
        html_path.write_text(session.page.content(), encoding="utf-8")
    except Exception:  # noqa: BLE001
        pass
    return str(screenshot_path), str(html_path)


def capture_one(
    session: PortalSession,
    definition: ScreenshotDefinition,
    *,
    screenshots_cfg: ScreenshotsConfig,
    output_dir: Path,
    debug_dir: Path,
    interaction_action: ActionDefinition | None = None,
    interaction_reset: ActionDefinition | None = None,
    extra_blocked_terms: list[str] | None = None,
) -> ScreenshotResult:
    attempts = max(1, screenshots_cfg.retry_count + 1)
    last_error: Exception | None = None
    last_category: str | None = None

    for attempt in range(1, attempts + 1):
        started = time.monotonic()
        try:
            session.page.goto(definition.url)
            _ready(session, definition, screenshots_cfg)

            if interaction_action is not None:
                blocked_term = matches_blocklist(
                    f"{definition.interaction_name or ''} {interaction_action.selector.describe()}",
                    extra_blocked_terms,
                )
                if blocked_term:
                    raise BlockedInteractionError(
                        f"Interaction '{definition.interaction_name}' matches blocked "
                        f"term '{blocked_term}' and was not explicitly overridden"
                    )
                _perform_action(session, interaction_action)
                _ready(session, definition, screenshots_cfg)

            target_path = output_dir / definition.relative_path
            target_path.parent.mkdir(parents=True, exist_ok=True)
            session.page.screenshot(path=str(target_path), full_page=definition.full_page)

            if interaction_reset is not None:
                _perform_action(session, interaction_reset)

            duration_ms = (time.monotonic() - started) * 1000
            log_step(
                logger,
                f"Captured {definition.relative_path}",
                step="screenshot",
                page_id=definition.page_id,
                interaction_id=definition.interaction_id,
                url=definition.url,
                attempt=attempt,
                elapsed_ms=duration_ms,
                result="success",
            )
            return ScreenshotResult(
                definition=definition,
                status="captured",
                attempt=attempt,
                duration_ms=duration_ms,
            )
        except Exception as exc:  # noqa: BLE001 - captured into the result, not swallowed
            last_error = exc
            last_category = type(exc).__name__
            duration_ms = (time.monotonic() - started) * 1000
            log_step(
                logger,
                f"Capture failed for {definition.relative_path}: {exc}",
                step="screenshot",
                page_id=definition.page_id,
                interaction_id=definition.interaction_id,
                url=definition.url,
                attempt=attempt,
                elapsed_ms=duration_ms,
                result="failure",
                error_category=last_category,
                level=logging.WARNING,
            )

    slug = definition.relative_path.replace("/", "__").replace(".png", "")
    debug_screenshot, debug_html = _save_debug_artifacts(session, debug_dir, slug)
    return ScreenshotResult(
        definition=definition,
        status="failed",
        attempt=attempts,
        duration_ms=0.0,
        error_category=last_category,
        error_message=str(last_error) if last_error else None,
        debug_screenshot_path=debug_screenshot,
        debug_html_path=debug_html,
    )
