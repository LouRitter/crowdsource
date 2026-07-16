from datetime import datetime, timezone

import pytest
from pydantic import ValidationError

from portal_doc_pipeline.inventory.models import (
    GroupDefinition,
    InventoryDocument,
    PageDefinition,
    SelectorDefinition,
)


def test_selector_requires_at_least_one_strategy():
    with pytest.raises(ValidationError):
        SelectorDefinition()


def test_selector_role_requires_name():
    with pytest.raises(ValidationError):
        SelectorDefinition(role="button")
    # OK once a name is supplied
    SelectorDefinition(role="button", name="Save filters")


def test_selector_describe_is_human_readable():
    selector = SelectorDefinition(test_id="open-filters-button")
    assert "test_id=open-filters-button" in selector.describe()


def test_inventory_iter_pages_orders_by_group_then_page_order():
    doc = InventoryDocument(
        client="acme",
        base_url="https://acme.example.com",
        generated_at=datetime.now(timezone.utc),
        groups=[
            GroupDefinition(
                name="Users",
                order=20,
                pages=[PageDefinition(id="user-list", name="User List", order=10, url="/users")],
            ),
            GroupDefinition(
                name="Dashboard",
                order=10,
                pages=[
                    PageDefinition(id="b-page", name="B Page", order=20, url="/b"),
                    PageDefinition(id="a-page", name="A Page", order=10, url="/a"),
                ],
            ),
        ],
    )
    ordered = [(group.name, page.id) for group, page in doc.iter_pages()]
    assert ordered == [
        ("Dashboard", "a-page"),
        ("Dashboard", "b-page"),
        ("Users", "user-list"),
    ]
