"""Flatten an approved inventory into an ordered, deterministic capture plan.

This is the single place that decides screenshot ordering and filenames, so
``screenshot.py`` and ``build_deck.py`` (phase 4) can never disagree with each other --
both walk the same ``ScreenshotDefinition`` list built here.
"""

from __future__ import annotations

import re

from portal_doc_pipeline.inventory.models import (
    GroupDefinition,
    InteractionDefinition,
    InventoryDocument,
    PageDefinition,
)
from portal_doc_pipeline.manifest.models import ScreenshotDefinition

_SLUG_RE = re.compile(r"[^a-z0-9]+")


def slugify(value: str) -> str:
    slug = _SLUG_RE.sub("-", value.strip().lower()).strip("-")
    return slug or "untitled"


def group_folder_name(group: GroupDefinition) -> str:
    return f"{group.order:03d}-{slugify(group.name)}"


def _base_filename(order: int, page: PageDefinition, interaction_name: str | None) -> str:
    stem = f"{order:03d}-{slugify(page.name)}"
    if interaction_name:
        stem += f"--{slugify(interaction_name)}"
    return stem + ".png"


def build_screenshot_plan(
    inventory: InventoryDocument, *, default_full_page: bool, default_mask_selectors: list[str]
) -> list[ScreenshotDefinition]:
    """Return the ordered list of captures: one per enabled page, plus one per enabled
    interaction on that page, sorted by (group.order, page.order, id) with each page's
    own capture always preceding its interactions.
    """
    plan: list[ScreenshotDefinition] = []
    for group in sorted(inventory.groups, key=lambda g: (g.order, g.name)):
        folder = group_folder_name(group)
        for page in sorted(group.pages, key=lambda p: (p.order, p.id)):
            if not page.enabled:
                continue
            route = page.url
            plan.append(
                ScreenshotDefinition(
                    group_name=group.name,
                    group_order=group.order,
                    page_id=page.id,
                    page_name=page.name,
                    page_order=page.order,
                    url=page.url,
                    route=route,
                    full_page=default_full_page,
                    ready_selector=page.ready_selector,
                    mask_selectors=list(default_mask_selectors),
                    relative_path=f"{folder}/{_base_filename(page.order, page, None)}",
                )
            )
            for interaction in sorted(page.interactions, key=lambda i: (i.order, i.id)):
                if not interaction.enabled:
                    continue
                plan.append(
                    ScreenshotDefinition(
                        group_name=group.name,
                        group_order=group.order,
                        page_id=page.id,
                        page_name=page.name,
                        page_order=page.order,
                        interaction_id=interaction.id,
                        interaction_name=interaction.name,
                        interaction_order=interaction.order,
                        url=page.url,
                        route=route,
                        full_page=default_full_page,
                        ready_selector=page.ready_selector,
                        mask_selectors=list(default_mask_selectors),
                        relative_path=(
                            f"{folder}/{_base_filename(interaction.order, page, interaction.name)}"
                        ),
                    )
                )
    return plan


def find_interaction(
    inventory: InventoryDocument, page_id: str, interaction_id: str
) -> InteractionDefinition:
    for _group, page in inventory.iter_pages():
        if page.id != page_id:
            continue
        for interaction in page.interactions:
            if interaction.id == interaction_id:
                return interaction
        break
    raise KeyError(f"Interaction '{interaction_id}' not found on page '{page_id}'")
