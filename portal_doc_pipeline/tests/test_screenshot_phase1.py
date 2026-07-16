import json
from datetime import datetime, timezone

import yaml

from portal_doc_pipeline import screenshot
from portal_doc_pipeline.config.models import (
    AuthenticationConfig,
    AuthStrategy,
    BrowserConfig,
    ClientConfig,
    ClientIdentity,
    EnvironmentConfig,
    ScreenshotsConfig,
)
from portal_doc_pipeline.inventory.io import save_inventory
from portal_doc_pipeline.inventory.models import (
    ActionDefinition,
    GroupDefinition,
    InteractionDefinition,
    InventoryDocument,
    PageDefinition,
    SelectorDefinition,
    WaitForDefinition,
)


def _write_client_config(path, fake_portal_base_url, browser_launch_kwargs):
    config = ClientConfig(
        client=ClientIdentity(id="fake", name="Fake Portal"),
        environment=EnvironmentConfig(name="test", base_url=fake_portal_base_url),
        authentication=AuthenticationConfig(
            strategy=AuthStrategy.PASSWORD_FORM,
            login_url="/login.html",
            username_env="FAKE_PORTAL_USERNAME",
            password_env="FAKE_PORTAL_PASSWORD",
            username_selector=SelectorDefinition(css="#username"),
            password_selector=SelectorDefinition(css="#password"),
            submit_selector=SelectorDefinition(id="login-submit"),
            success_selector=SelectorDefinition(id="dashboard-heading"),
        ),
        browser=BrowserConfig(
            headless=True,
            timeout_ms=5000,
            extra_chromium_args=browser_launch_kwargs["extra_chromium_args"],
            executable_path=browser_launch_kwargs["executable_path"],
        ),
        screenshots=ScreenshotsConfig(
            mask_selectors=["[data-testid='current-time']"],
            wait_after_ms=50,
            retry_count=0,
        ),
    )
    path.write_text(yaml.safe_dump(config.model_dump(mode="json", exclude_none=True)), encoding="utf-8")


def _write_inventory(path, fake_portal_base_url):
    inventory = InventoryDocument(
        client="fake",
        base_url=fake_portal_base_url,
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
                        url=f"{fake_portal_base_url}/dashboard.html",
                        ready_selector=SelectorDefinition(id="dashboard-heading"),
                        interactions=[
                            InteractionDefinition(
                                id="open-notifications",
                                name="Notifications Modal",
                                order=20,
                                action=ActionDefinition(
                                    type="click",
                                    selector=SelectorDefinition(id="notifications-button"),
                                ),
                                wait_for=WaitForDefinition(role="dialog"),
                                reset=ActionDefinition(
                                    type="click",
                                    selector=SelectorDefinition(id="notifications-close"),
                                ),
                            )
                        ],
                    )
                ],
            )
        ],
    )
    save_inventory(inventory, path)


def test_end_to_end_screenshot_run_produces_expected_files_and_manifest(
    fake_portal_base_url, browser_launch_kwargs, monkeypatch, tmp_path
):
    monkeypatch.setenv("FAKE_PORTAL_USERNAME", "demo")
    monkeypatch.setenv("FAKE_PORTAL_PASSWORD", "demo123")

    client_path = tmp_path / "client.yaml"
    inventory_path = tmp_path / "inventory.yaml"
    output_root = tmp_path / "output"
    _write_client_config(client_path, fake_portal_base_url, browser_launch_kwargs)
    _write_inventory(inventory_path, fake_portal_base_url)

    manifest = screenshot.run(client_path, inventory_path, output_root, run_id="test-run")

    assert manifest.client_id == "fake"
    assert manifest.run_id == "test-run"
    assert manifest.pipeline_version
    assert len(manifest.screenshots) == 2
    assert [r.status for r in manifest.screenshots] == ["captured", "captured"]

    run_dir = output_root / "fake" / "test-run"
    expected_files = [
        run_dir / "screenshots" / "010-dashboard" / "010-dashboard-home.png",
        run_dir / "screenshots" / "010-dashboard" / "020-dashboard-home--notifications-modal.png",
    ]
    for expected_file in expected_files:
        assert expected_file.exists(), f"missing {expected_file}"
        assert expected_file.stat().st_size > 0

    manifest_path = run_dir / "run-manifest.json"
    assert manifest_path.exists()
    on_disk = json.loads(manifest_path.read_text())
    assert on_disk["run_id"] == "test-run"
    assert [s["definition"]["relative_path"] for s in on_disk["screenshots"]] == [
        "010-dashboard/010-dashboard-home.png",
        "010-dashboard/020-dashboard-home--notifications-modal.png",
    ]

    latest_pointer = output_root / "fake" / "latest"
    assert latest_pointer.exists()
    log_file = run_dir / "logs" / "pipeline.log"
    assert log_file.exists()
    assert "demo123" not in log_file.read_text()


def test_rerun_with_same_inputs_is_deterministic(
    fake_portal_base_url, browser_launch_kwargs, monkeypatch, tmp_path
):
    monkeypatch.setenv("FAKE_PORTAL_USERNAME", "demo")
    monkeypatch.setenv("FAKE_PORTAL_PASSWORD", "demo123")

    client_path = tmp_path / "client.yaml"
    inventory_path = tmp_path / "inventory.yaml"
    output_root = tmp_path / "output"
    _write_client_config(client_path, fake_portal_base_url, browser_launch_kwargs)
    _write_inventory(inventory_path, fake_portal_base_url)

    first = screenshot.run(client_path, inventory_path, output_root, run_id="run-a")
    second = screenshot.run(client_path, inventory_path, output_root, run_id="run-b")

    first_paths = [s.definition.relative_path for s in first.screenshots]
    second_paths = [s.definition.relative_path for s in second.screenshots]
    assert first_paths == second_paths
    assert [s.status for s in first.screenshots] == [s.status for s in second.screenshots]
