# Portal Documentation Pipeline

A repeatable Python automation pipeline for documenting authenticated client web
portals: discover pages and UI states, get a human to review and approve an
inventory, capture deterministic screenshots, and assemble them into a PowerPoint
deck.

> **Review AI-generated output before it goes into a client deliverable.** This
> pipeline automates discovery and capture, but screenshots, the generated
> inventory, and any deck built from them must be reviewed by a person before
> they're used in client-facing material.

## Status: Phase 1 of 5

This package is being built incrementally (see "Roadmap" below). **Implemented and
tested today:**

- Typed configuration and inventory models (Pydantic v2)
- All four authentication strategies (`password_form`, `manual_checkpoint`,
  `storage_state`, `sso_manual`)
- A reusable Playwright browser session (one authenticated context per run)
- `screenshot.py`: walks an approved inventory in explicit order, authenticates
  once, captures deterministic screenshots with animation-disabling/masking, retries
  on failure, and writes a machine-readable run manifest

**Not yet implemented** (see the docstring in each file for the planned behavior):
`discover.py` (crawl + interactive UI state discovery), `validate_inventory.py`
(warnings + HTML review report), `build_deck.py` (PowerPoint assembly),
`pipeline.py` (top-level orchestrator with a discovery-approval pause). Until
`discover.py` exists, you write the inventory YAML by hand against
`portal_doc_pipeline.inventory.models.InventoryDocument` -- see
`clients/acme.example.inventory.approved.yaml`.

## Setup

Requires Python 3.11+.

```bash
cd portal_doc_pipeline
python3 -m venv .venv
source .venv/bin/activate
pip install -e ".[dev]"
playwright install chromium   # skip if your environment already has Chromium
                               # pre-installed and PLAYWRIGHT_BROWSERS_PATH set
```

Run the tests:

```bash
pytest
```

The test suite spins up a tiny static "fake portal" (`tests/fixtures/portal/`) on a
local port and drives it end-to-end -- no network access or real client credentials
required.

## Usage (Phase 1: screenshots from an approved inventory)

```bash
python -m portal_doc_pipeline.screenshot \
  --client clients/acme.yaml \
  --inventory output/acme/inventory.approved.yaml
```

This produces:

```
output/<client-id>/<run-id>/
  logs/pipeline.log
  screenshots/
    010-<group-slug>/
      010-<page-slug>.png
      020-<page-slug>--<interaction-slug>.png
  debug/                  # only written for failed captures: page screenshot + HTML
  run-manifest.json
output/<client-id>/latest  # symlink (or, if symlinks are unsupported, a pointer file)
                           # to the most recent run-id
```

Screenshot ordering and filenames are entirely driven by the `order` fields in the
inventory -- never by capture time or filesystem sort order. See
`clients/acme.example.run-manifest.json` for a fully worked example manifest.

### Client configuration

Copy `clients/acme.example.yaml` to `clients/<your-client>.yaml`. Key sections:

- `client` / `environment`: identity and base URL
- `authentication`: see below
- `browser`: viewport, device scale factor, locale/timezone, timeout, and an
  optional `executable_path` to pin a specific Chromium build for determinism
- `discovery`: seed paths, crawl limits, blocklist additions (used by Phase 2/3)
- `screenshots`: full-page vs. viewport, animation disabling, CSS selectors to mask,
  retry count, whether to stop on the first failure
- `powerpoint`: template and section/TOC toggles (used by Phase 4)

**Never put literal credentials in a client YAML file.** `username_env` /
`password_env` name environment variables that are resolved at runtime; wire those
to your secret manager of choice in whatever process launches the pipeline.

### Authentication strategies

| Strategy            | What it does                                                                 | Needs a human? |
|----------------------|-------------------------------------------------------------------------------|----------------|
| `password_form`      | Fills a standard username/password form and submits it                      | No |
| `storage_state`       | Reuses a previously saved Playwright storage-state file (cookies + localStorage) | No, once a state file exists |
| `manual_checkpoint`   | Opens the browser and waits for you to press Enter after logging in by hand | Yes, every run (unless it saves storage state -- see below) |
| `sso_manual`          | Navigates to the SSO URL and waits for you to complete the flow by hand      | Yes, every run (unless it saves storage state -- see below) |

**Manual login, MFA, and CAPTCHA.** This pipeline never attempts to bypass MFA,
CAPTCHA, or any other access control. For portals that require them, use
`manual_checkpoint` or `sso_manual`:

1. Set `browser.headless: false` so you can see and interact with the window.
2. Run the pipeline. It navigates to the login (or SSO) page and prints the
   configured `manual_prompt`, then blocks.
3. In the opened browser window, complete username/password, MFA, CAPTCHA, or SSO
   by hand.
4. Return to the terminal and press Enter. The pipeline verifies `success_selector`
   (if configured) and continues.
5. If `save_storage_state_after_manual_login` is `true` (the default) and
   `storage_state_path` is set, the authenticated session is saved to that path.
   Subsequent runs can switch `authentication.strategy` to `storage_state` and skip
   the manual step entirely -- until the session expires, at which point
   `storage_state` fails loudly (it does not silently screenshot a login page) and
   you re-run the manual checkpoint once to refresh it.

Storage state files contain live session credentials -- treat
`.auth/<client>.json` like a secret (it's already gitignored here) and store it
outside version control in any shared/CI environment.

### Selector strategy

Selectors in the inventory are structured data, resolved in this preference order
(see `browser/selectors.py`): `test_id` -> `role` + `name` -> `label` -> `id` ->
`css` -> `xpath` -> `text`. Prefer the earliest strategy that's actually stable on
the target portal; when nothing stable exists, that's exactly the kind of thing a
human reviewer should flag for a `data-testid` to be added.

### Safety

Interactions whose name or selector text matches a blocklist (delete, remove,
submit, send, approve, reject, purchase, pay, save, update, create, invite,
publish, logout, ...) are refused at capture time even if they appear `enabled` in
the inventory, unless the interaction also sets `override_blocklist: true` -- an
explicit, visible, per-interaction human decision. See `safety.py`.

## Roadmap

| Phase | Adds |
|-------|------|
| 1 (done) | Project structure, config/inventory/manifest models, all auth strategies, browser session, `screenshot.py`, tests |
| 2 | `discover.py`: same-origin crawl, URL normalization/dedup, dynamic-record-id grouping |
| 3 | Interactive UI state discovery (modals/drawers/tabs/accordions/dropdowns), `ReviewItem` generation, blocklist-aware discovery |
| 4 | `build_deck.py`: PowerPoint assembly with captions, section slides, TOC |
| 5 | `pipeline.py` orchestrator with a discovery-approval pause, crawl resume, `validate_inventory.py` + HTML review report, retries/debug artifacts polish |

## Project layout

```
portal_doc_pipeline/
  pyproject.toml
  clients/                 # example configs, inventories, manifest (see below)
  templates/               # optional .pptx template (Phase 4)
  src/portal_doc_pipeline/
    config/                # ClientConfig and friends
    inventory/             # InventoryDocument, SelectorDefinition, ReviewItem
    auth/                  # authentication strategies
    browser/               # Playwright session, selector resolution, stabilization CSS
    manifest/              # RunManifest, ScreenshotDefinition/Result, DeckBuildResult
    planning.py            # inventory -> ordered ScreenshotDefinition plan
    capture.py             # executes one ScreenshotDefinition (retry, debug artifacts)
    safety.py              # destructive-action blocklist
    screenshot.py          # Phase 1 CLI (implemented)
    discover.py            # Phase 2/3 CLI (documented stub)
    validate_inventory.py  # Phase 5 CLI (documented stub)
    build_deck.py          # Phase 4 CLI (documented stub)
    pipeline.py            # Phase 5 orchestrator (documented stub)
  tests/
    fixtures/portal/       # static login.html + dashboard.html used as a fake portal
```

### Example files in `clients/`

- `acme.example.yaml` -- example `ClientConfig`
- `acme.example.inventory.generated.yaml` -- what `discover.py` will produce, pre-review
- `acme.example.review-items.yaml` -- ambiguities recorded instead of guessed
- `acme.example.inventory.approved.yaml` -- the same inventory after human review
- `acme.example.run-manifest.json` -- a fully worked `screenshot.py` output
