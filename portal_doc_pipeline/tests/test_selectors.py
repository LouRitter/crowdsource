import pytest
from playwright.sync_api import sync_playwright

from portal_doc_pipeline.browser.selectors import resolve
from portal_doc_pipeline.inventory.models import SelectorDefinition

SAMPLE_HTML = """
<html><body>
  <button data-testid="save-btn">Save draft</button>
  <button aria-label="Open filters" role="button" id="filters-btn">Filters</button>
  <label for="email-input">Email</label>
  <input id="email-input" />
  <div id="stable-id">stable</div>
  <span class="js-abc123">css target</span>
</body></html>
"""


@pytest.fixture()
def page(browser_launch_kwargs):
    with sync_playwright() as playwright:
        browser = playwright.chromium.launch(
            headless=True,
            args=browser_launch_kwargs["extra_chromium_args"],
            executable_path=browser_launch_kwargs["executable_path"],
        )
        pg = browser.new_page()
        pg.set_content(SAMPLE_HTML)
        yield pg
        browser.close()


def test_resolve_by_test_id(page):
    locator = resolve(page, SelectorDefinition(test_id="save-btn"))
    assert locator.inner_text() == "Save draft"


def test_resolve_by_role_and_name(page):
    locator = resolve(page, SelectorDefinition(role="button", name="Filters"))
    assert locator.get_attribute("id") == "filters-btn"


def test_resolve_by_label(page):
    locator = resolve(page, SelectorDefinition(label="Email"))
    assert locator.get_attribute("id") == "email-input"


def test_resolve_by_id(page):
    locator = resolve(page, SelectorDefinition(id="stable-id"))
    assert locator.inner_text() == "stable"


def test_resolve_by_css(page):
    locator = resolve(page, SelectorDefinition(css=".js-abc123"))
    assert locator.inner_text() == "css target"
