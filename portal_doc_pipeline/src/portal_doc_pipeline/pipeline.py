"""Top-level orchestrator -- PLANNED FOR PHASE 5, not yet implemented.

    python pipeline.py --client clients/acme.yaml --mode discover
    python pipeline.py --client clients/acme.yaml --mode screenshot
    python pipeline.py --client clients/acme.yaml --mode deck
    python pipeline.py --client clients/acme.yaml --mode all
    python pipeline.py --client clients/acme.yaml --mode all \\
        --approved-inventory output/acme/inventory.approved.yaml

When implemented, ``--mode all`` without ``--approved-inventory`` will run discovery,
write ``inventory.generated.yaml``, and stop -- printing instructions for the human
reviewer -- rather than assuming discovered routes/interactions are approved. Passing
``--approved-inventory`` is the explicit signal that a human has reviewed the file, at
which point screenshot capture (already implemented -- see ``screenshot.py``) and deck
building (Phase 4 -- see ``build_deck.py``) proceed against exactly that file.
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--client", required=True, type=Path, help="Path to the client YAML config")
    parser.add_argument(
        "--mode", choices=["discover", "screenshot", "deck", "all"], default="all"
    )
    parser.add_argument(
        "--approved-inventory",
        type=Path,
        default=None,
        help="Path to a human-approved inventory YAML; required for --mode all to proceed past discovery",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    build_arg_parser().parse_args(argv)
    print(
        "pipeline.py orchestration is not implemented yet (planned for Phase 5). "
        "For now, run screenshot.py directly against a hand-written or approved "
        "inventory (see this module's docstring).",
        file=sys.stderr,
    )
    return 1


if __name__ == "__main__":
    sys.exit(main())
