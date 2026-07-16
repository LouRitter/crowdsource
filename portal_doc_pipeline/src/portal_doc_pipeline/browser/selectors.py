"""Resolve a structured ``SelectorDefinition`` into a Playwright ``Locator``.

Preference order (most to least stable): data-testid -> ARIA role+accessible name ->
label text -> stable element id -> stable CSS selector -> XPath. Only the first
strategy present on the definition is used -- SelectorDefinition validation already
requires at least one, so callers get a single, predictable Locator per definition.
"""

from __future__ import annotations

from playwright.sync_api import Locator, Page

from portal_doc_pipeline.inventory.models import SelectorDefinition


def resolve(page: Page, selector: SelectorDefinition) -> Locator:
    if selector.test_id:
        return page.get_by_test_id(selector.test_id)
    if selector.role:
        return page.get_by_role(selector.role, name=selector.name)  # type: ignore[arg-type]
    if selector.label:
        return page.get_by_label(selector.label)
    if selector.id:
        return page.locator(f"#{selector.id}")
    if selector.css:
        return page.locator(selector.css)
    if selector.xpath:
        return page.locator(f"xpath={selector.xpath}")
    if selector.text:
        return page.get_by_text(selector.text)
    raise ValueError(f"SelectorDefinition has no usable strategy: {selector!r}")
