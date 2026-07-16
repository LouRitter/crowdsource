"""PowerPoint deck generation -- PLANNED FOR PHASE 4, not yet implemented.

    python -m portal_doc_pipeline.build_deck \\
        --client clients/acme.yaml \\
        --manifest output/acme/<run-id>/run-manifest.json \\
        --output output/acme/<run-id>/acme-portal-review.pptx

When implemented, this will read the ``RunManifest`` (see ``manifest/models.py``,
already produced by ``screenshot.py``), walk its ``screenshots`` list in the order
already fixed by ``planning.build_screenshot_plan`` (group, page, interaction), and
build a deterministic deck: title slide, optional table of contents, a section-divider
slide per group, and one screenshot slide per capture with a caption (page name, UI
state name, route) and speaker notes containing the full URL and discovery metadata.
It will fail clearly if the manifest references a screenshot file that does not exist,
and it will produce a ``DeckBuildResult`` (see ``manifest/models.py``) listing included
and excluded screenshots -- never inferring slide order from file creation time.
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--client", required=True, type=Path, help="Path to the client YAML config")
    parser.add_argument("--manifest", required=True, type=Path, help="Path to run-manifest.json")
    parser.add_argument("--output", required=True, type=Path, help="Path to write the .pptx deck")
    return parser


def main(argv: list[str] | None = None) -> int:
    build_arg_parser().parse_args(argv)
    print(
        "build_deck.py is not implemented yet (planned for Phase 4). "
        "See this module's docstring for the intended behavior.",
        file=sys.stderr,
    )
    return 1


if __name__ == "__main__":
    sys.exit(main())
