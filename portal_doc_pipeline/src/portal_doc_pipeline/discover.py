"""Discovery script -- PLANNED FOR PHASE 2/3, not yet implemented.

    python -m portal_doc_pipeline.discover --client clients/acme.yaml

When implemented, this will authenticate via the configured strategy, crawl
same-origin links from ``discovery.seed_paths`` up to ``max_depth``/``max_pages``,
normalize and dedupe URLs, group routes that differ only by a dynamic record ID,
detect interactive UI states (modals, drawers, tabs, accordions, dropdowns, filters,
pagination), skip anything matching the safety blocklist (see ``safety.py``), and
write:

  output/<client>/<run>/discovery/inventory.generated.yaml
  output/<client>/<run>/discovery/review-items.yaml
  output/<client>/<run>/discovery/discovery-report.html

The generated inventory uses the same ``InventoryDocument`` model that
``screenshot.py`` already consumes (see ``inventory/models.py`` and
``inventory/io.py``), and ambiguous cases are recorded as ``ReviewItem`` entries
(see ``safety.py`` and ``inventory/models.py``) rather than guessed.
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--client", required=True, type=Path, help="Path to the client YAML config")
    parser.add_argument(
        "--output-root", type=Path, default=Path("output"), help="Root directory for run artifacts"
    )
    parser.add_argument("--resume", action="store_true", help="Resume a previously saved crawl")
    return parser


def main(argv: list[str] | None = None) -> int:
    build_arg_parser().parse_args(argv)
    print(
        "discover.py is not implemented yet (planned for Phase 2/3). "
        "See this module's docstring for the intended behavior, or write an inventory "
        "YAML by hand against portal_doc_pipeline.inventory.models.InventoryDocument "
        "and run screenshot.py directly (see clients/acme.example.inventory.yaml).",
        file=sys.stderr,
    )
    return 1


if __name__ == "__main__":
    sys.exit(main())
