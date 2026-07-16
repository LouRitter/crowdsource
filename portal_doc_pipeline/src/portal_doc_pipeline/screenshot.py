"""Deterministic screenshot runner (Phase 1).

    python -m portal_doc_pipeline.screenshot \\
        --client clients/acme.yaml \\
        --inventory clients/acme.example.inventory.yaml

Authenticates once, walks the approved inventory in explicit (group, page,
interaction) order, and writes screenshots + a machine-readable run manifest under
``output/<client-id>/<run-id>/``. A ``latest`` pointer in the same client directory
always refers to the most recent run.
"""

from __future__ import annotations

import argparse
import logging
import sys
from datetime import datetime, timezone
from pathlib import Path

from portal_doc_pipeline import __version__
from portal_doc_pipeline.capture import capture_one
from portal_doc_pipeline.config.loader import load_client_config
from portal_doc_pipeline.gitinfo import current_git_commit
from portal_doc_pipeline.inventory.io import load_inventory
from portal_doc_pipeline.logging_utils import configure_logging, log_step
from portal_doc_pipeline.manifest.io import save_manifest
from portal_doc_pipeline.manifest.models import BrowserMetadata, EnvironmentMetadata, RunManifest
from portal_doc_pipeline.planning import build_screenshot_plan, find_interaction
from portal_doc_pipeline.browser.session import open_session


def _new_run_id() -> str:
    return datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")


def _update_latest_pointer(client_dir: Path, run_id: str) -> None:
    latest = client_dir / "latest"
    try:
        if latest.is_symlink() or latest.exists():
            latest.unlink()
        latest.symlink_to(run_id, target_is_directory=True)
    except OSError:
        # Some filesystems (or sandboxes) disallow symlinks -- fall back to a plain
        # pointer file so downstream tooling can still discover the latest run.
        latest.write_text(run_id + "\n", encoding="utf-8")


def run(client_config_path: Path, inventory_path: Path, output_root: Path, run_id: str | None) -> RunManifest:
    config = load_client_config(client_config_path)
    inventory = load_inventory(inventory_path)

    run_id = run_id or _new_run_id()
    client_dir = output_root / config.client.id
    run_dir = client_dir / run_id
    screenshots_dir = run_dir / "screenshots"
    debug_dir = run_dir / "debug"
    logs_dir = run_dir / "logs"

    logger = configure_logging(logs_dir)
    log_step(
        logger,
        f"Starting screenshot run {run_id} for client {config.client.id}",
        step="screenshot-run",
        client=config.client.id,
    )

    plan = build_screenshot_plan(
        inventory,
        default_full_page=config.screenshots.full_page,
        default_mask_selectors=config.screenshots.mask_selectors,
    )
    log_step(logger, f"Planned {len(plan)} captures", step="screenshot-run", client=config.client.id)

    results = []
    with open_session(config) as session:
        for definition in plan:
            interaction_action = None
            interaction_reset = None
            if definition.interaction_id:
                interaction = find_interaction(inventory, definition.page_id, definition.interaction_id)
                interaction_action = interaction.action
                interaction_reset = interaction.reset

            result = capture_one(
                session,
                definition,
                screenshots_cfg=config.screenshots,
                output_dir=screenshots_dir,
                debug_dir=debug_dir,
                interaction_action=interaction_action,
                interaction_reset=interaction_reset,
                extra_blocked_terms=config.discovery.extra_blocked_terms,
            )
            results.append(result)
            if result.status == "failed" and not config.screenshots.continue_on_error:
                log_step(
                    logger,
                    "Stopping run after failed capture (continue_on_error is false)",
                    step="screenshot-run",
                    client=config.client.id,
                    result="aborted",
                    level=logging.ERROR,
                )
                break

    manifest = RunManifest(
        run_id=run_id,
        client_id=config.client.id,
        pipeline_version=__version__,
        git_commit=current_git_commit(),
        generated_at=datetime.now(timezone.utc),
        environment=EnvironmentMetadata(
            name=config.environment.name, base_url=config.environment.base_url
        ),
        browser=BrowserMetadata(
            headless=config.browser.headless,
            viewport_width=config.browser.viewport.width,
            viewport_height=config.browser.viewport.height,
            device_scale_factor=config.browser.device_scale_factor,
            locale=config.browser.locale,
            timezone_id=config.browser.timezone_id,
        ),
        screenshots=results,
    )
    save_manifest(manifest, run_dir / "run-manifest.json")
    _update_latest_pointer(client_dir, run_id)

    failed = manifest.failed()
    log_step(
        logger,
        f"Run complete: {len(manifest.successful())} captured, {len(failed)} failed",
        step="screenshot-run",
        client=config.client.id,
        result="failure" if failed else "success",
    )
    return manifest


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--client", required=True, type=Path, help="Path to the client YAML config")
    parser.add_argument(
        "--inventory", required=True, type=Path, help="Path to the approved inventory YAML"
    )
    parser.add_argument(
        "--output-root", type=Path, default=Path("output"), help="Root directory for run artifacts"
    )
    parser.add_argument("--run-id", type=str, default=None, help="Override the generated run ID")
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_arg_parser().parse_args(argv)
    manifest = run(args.client, args.inventory, args.output_root, args.run_id)
    return 1 if manifest.failed() else 0


if __name__ == "__main__":
    sys.exit(main())
