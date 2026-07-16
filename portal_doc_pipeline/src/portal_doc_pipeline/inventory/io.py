"""Deterministic YAML load/dump for inventory and review-item documents.

Dumping always sorts top-level keys in a fixed, readable order (not alphabetically --
alphabetical would scatter e.g. ``id``/``name``/``order`` in an unhelpful way) and never
reorders list items -- list order is caller-controlled and semantically meaningful.
"""

from __future__ import annotations

from pathlib import Path

import yaml

from portal_doc_pipeline.inventory.models import InventoryDocument, ReviewItemsDocument

_KEY_ORDER = [
    "client",
    "base_url",
    "generated_at",
    "groups",
    "name",
    "order",
    "pages",
    "id",
    "url",
    "discovered_from",
    "breadcrumb",
    "heading",
    "enabled",
    "ready_selector",
    "interactions",
    "action",
    "wait_for",
    "reset",
    "override_blocklist",
    "notes",
    "type",
    "selector",
    "value",
    "role",
    "state",
    "timeout_ms",
    "test_id",
    "label",
    "css",
    "xpath",
    "text",
    "review_items",
    "page",
    "description",
    "suggested_action",
    "severity",
]
_KEY_RANK = {key: index for index, key in enumerate(_KEY_ORDER)}


def _ordered_representer(dumper: yaml.Dumper, data: dict) -> yaml.Node:
    items = sorted(data.items(), key=lambda kv: (_KEY_RANK.get(kv[0], len(_KEY_ORDER)), kv[0]))
    return dumper.represent_mapping("tag:yaml.org,2002:map", items)


class _OrderedDumper(yaml.SafeDumper):
    pass


_OrderedDumper.add_representer(dict, _ordered_representer)


def _dump(data: dict) -> str:
    return yaml.dump(
        data,
        Dumper=_OrderedDumper,
        default_flow_style=False,
        sort_keys=False,
        allow_unicode=True,
    )


def load_inventory(path: Path) -> InventoryDocument:
    with path.open("r", encoding="utf-8") as handle:
        raw = yaml.safe_load(handle) or {}
    return InventoryDocument.model_validate(raw)


def save_inventory(document: InventoryDocument, path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    data = document.model_dump(mode="json", exclude_none=True)
    path.write_text(_dump(data), encoding="utf-8")


def load_review_items(path: Path) -> ReviewItemsDocument:
    with path.open("r", encoding="utf-8") as handle:
        raw = yaml.safe_load(handle) or {}
    return ReviewItemsDocument.model_validate(raw)


def save_review_items(document: ReviewItemsDocument, path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    data = document.model_dump(mode="json", exclude_none=True)
    path.write_text(_dump(data), encoding="utf-8")
