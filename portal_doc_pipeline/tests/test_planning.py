from datetime import datetime, timezone

from portal_doc_pipeline.inventory.models import (
    ActionDefinition,
    GroupDefinition,
    InteractionDefinition,
    InventoryDocument,
    PageDefinition,
    SelectorDefinition,
    WaitForDefinition,
)
from portal_doc_pipeline.planning import build_screenshot_plan, find_interaction, slugify


def _sample_inventory() -> InventoryDocument:
    return InventoryDocument(
        client="acme",
        base_url="https://acme.example.com",
        generated_at=datetime.now(timezone.utc),
        groups=[
            GroupDefinition(
                name="Dashboard",
                order=10,
                pages=[
                    PageDefinition(
                        id="dashboard-home",
                        name="Dashboard Home",
                        order=10,
                        url="/dashboard",
                        interactions=[
                            InteractionDefinition(
                                id="open-notifications",
                                name="Notifications Modal",
                                order=20,
                                action=ActionDefinition(
                                    type="click",
                                    selector=SelectorDefinition(role="button", name="Notifications"),
                                ),
                                wait_for=WaitForDefinition(role="dialog"),
                            ),
                            InteractionDefinition(
                                id="disabled-one",
                                name="Disabled Interaction",
                                order=30,
                                action=ActionDefinition(
                                    type="click", selector=SelectorDefinition(css="#whatever")
                                ),
                                enabled=False,
                            ),
                        ],
                    )
                ],
            )
        ],
    )


def test_build_screenshot_plan_orders_page_before_its_interactions_and_skips_disabled():
    plan = build_screenshot_plan(_sample_inventory(), default_full_page=False, default_mask_selectors=[])
    assert [p.relative_path for p in plan] == [
        "010-dashboard/010-dashboard-home.png",
        "010-dashboard/020-dashboard-home--notifications-modal.png",
    ]


def test_plan_is_deterministic_across_calls():
    inventory = _sample_inventory()
    first = build_screenshot_plan(inventory, default_full_page=False, default_mask_selectors=[])
    second = build_screenshot_plan(inventory, default_full_page=False, default_mask_selectors=[])
    assert [p.relative_path for p in first] == [p.relative_path for p in second]


def test_find_interaction_looks_up_by_page_and_interaction_id():
    inventory = _sample_inventory()
    interaction = find_interaction(inventory, "dashboard-home", "open-notifications")
    assert interaction.name == "Notifications Modal"


def test_slugify_normalizes_names():
    assert slugify("Dashboard Home") == "dashboard-home"
    assert slugify("User List -- Filter Drawer!") == "user-list-filter-drawer"
