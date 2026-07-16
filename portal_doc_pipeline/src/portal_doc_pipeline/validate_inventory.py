"""Inventory validation script -- PLANNED FOR PHASE 5, not yet implemented.

    python -m portal_doc_pipeline.validate_inventory --inventory output/acme/inventory.yaml

When implemented, this will load an ``InventoryDocument`` (see ``inventory/models.py``)
and report, without mutating the file:

  - duplicate page/interaction IDs
  - duplicate normalized URLs
  - missing names or ordering values
  - selectors that can't be resolved (invalid/ambiguous ``SelectorDefinition``)
  - interactions with no ``wait_for``/``reset`` behavior
  - pages that return non-2xx or time out when visited
  - interactions whose name/text matches the safety blocklist (see ``safety.py``)
    without an explicit ``override_blocklist: true``
  - inconsistent grouping (e.g. a page's group order conflicting with its siblings)

and optionally render an HTML review report (page, URL, group, order, discovered
navigation path, discovered interactions, warnings, approve/reject status) -- read-only;
the YAML inventory remains the source of truth and is never edited by this script.
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--inventory", required=True, type=Path, help="Path to the inventory YAML")
    parser.add_argument(
        "--html-report", type=Path, default=None, help="Optional path to write an HTML review report"
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    build_arg_parser().parse_args(argv)
    print(
        "validate_inventory.py is not implemented yet (planned for Phase 5). "
        "See this module's docstring for the intended checks.",
        file=sys.stderr,
    )
    return 1


if __name__ == "__main__":
    sys.exit(main())
