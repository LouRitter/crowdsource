"""CSS injection to make screenshots deterministic: disable animations/transitions and
mask unstable content (timestamps, rotating banners, usernames, notification badges).
"""

from __future__ import annotations

from playwright.sync_api import Page

_ANIMATION_KILL_CSS = """
*, *::before, *::after {
  animation-duration: 0s !important;
  animation-delay: 0s !important;
  transition-duration: 0s !important;
  transition-delay: 0s !important;
  scroll-behavior: auto !important;
}
html {
  caret-color: transparent !important;
}
"""


def _mask_css(selectors: list[str]) -> str:
    if not selectors:
        return ""
    joined = ",\n".join(selectors)
    return f"""
{joined} {{
  visibility: hidden !important;
  background: #cccccc !important;
}}
"""


def apply_stabilization(page: Page, *, disable_animations: bool, mask_selectors: list[str]) -> None:
    css = ""
    if disable_animations:
        css += _ANIMATION_KILL_CSS
    css += _mask_css(mask_selectors)
    if css.strip():
        page.add_style_tag(content=css)


def wait_for_fonts_and_images(page: Page, *, timeout_ms: int = 5000) -> None:
    """Wait for web fonts and same-origin images to finish loading, on a best-effort
    basis -- a slow/broken third-party image must not hang the whole capture.
    """
    try:
        page.evaluate(
            """
            () => document.fonts ? document.fonts.ready.then(() => true) : Promise.resolve(true)
            """
        )
    except Exception:  # noqa: BLE001 - best effort
        pass
    try:
        page.wait_for_function(
            """
            () => Array.from(document.images).every(img => img.complete)
            """,
            timeout=timeout_ms,
        )
    except Exception:  # noqa: BLE001 - best effort, some images may never finish
        pass


def scroll_to_top(page: Page) -> None:
    page.evaluate("() => window.scrollTo(0, 0)")
