"""Typed client configuration models.

A ``ClientConfig`` describes *how to reach and drive* one client's portal: where it
lives, how to log in, and the browser/discovery/screenshot/deck settings to use. It is
committed to the repo (per client) and must never contain literal secrets -- credentials
are always referenced by environment variable name.
"""

from __future__ import annotations

from enum import Enum

from pydantic import BaseModel, ConfigDict, Field, field_validator

from portal_doc_pipeline.inventory.models import SelectorDefinition


class StrictModel(BaseModel):
    model_config = ConfigDict(extra="forbid")


class AuthStrategy(str, Enum):
    PASSWORD_FORM = "password_form"
    MANUAL_CHECKPOINT = "manual_checkpoint"
    STORAGE_STATE = "storage_state"
    SSO_MANUAL = "sso_manual"


class ClientIdentity(StrictModel):
    id: str
    name: str


class EnvironmentConfig(StrictModel):
    name: str
    base_url: str

    @field_validator("base_url")
    @classmethod
    def _no_trailing_slash(cls, value: str) -> str:
        return value.rstrip("/")


class AuthenticationConfig(StrictModel):
    strategy: AuthStrategy
    storage_state_path: str | None = None
    username_env: str | None = None
    password_env: str | None = None
    login_url: str | None = None
    username_selector: SelectorDefinition | None = None
    password_selector: SelectorDefinition | None = None
    submit_selector: SelectorDefinition | None = None
    success_selector: SelectorDefinition | None = None
    manual_prompt: str = (
        "Complete login (and any MFA/CAPTCHA) in the opened browser window, "
        "then press Enter here to continue."
    )
    save_storage_state_after_manual_login: bool = True

    @field_validator("strategy")
    @classmethod
    def _validate_requirements(cls, value: AuthStrategy) -> AuthStrategy:
        return value


class ViewportConfig(StrictModel):
    width: int = Field(gt=0, default=1440)
    height: int = Field(gt=0, default=1100)


class BrowserConfig(StrictModel):
    headless: bool = True
    viewport: ViewportConfig = Field(default_factory=ViewportConfig)
    device_scale_factor: float = 1.0
    timeout_ms: int = 30_000
    locale: str = "en-US"
    timezone_id: str = "UTC"
    extra_chromium_args: list[str] = Field(default_factory=list)
    # Pin a specific Chromium build for cross-run determinism (see README's
    # determinism notes). Left unset, Playwright resolves its own managed browser.
    executable_path: str | None = None


class DiscoveryConfig(StrictModel):
    seed_paths: list[str] = Field(default_factory=lambda: ["/"])
    max_depth: int = 5
    max_pages: int = 200
    allowed_hosts: list[str] = Field(default_factory=list)
    ignored_paths: list[str] = Field(default_factory=list)
    extra_blocked_terms: list[str] = Field(default_factory=list)


class ScreenshotsConfig(StrictModel):
    full_page: bool = False
    disable_animations: bool = True
    mask_selectors: list[str] = Field(default_factory=list)
    wait_after_ms: int = 250
    retry_count: int = 2
    continue_on_error: bool = True


class PowerPointConfig(StrictModel):
    template_path: str | None = None
    include_table_of_contents: bool = True
    include_section_slides: bool = True


class ClientConfig(StrictModel):
    client: ClientIdentity
    environment: EnvironmentConfig
    authentication: AuthenticationConfig
    browser: BrowserConfig = Field(default_factory=BrowserConfig)
    discovery: DiscoveryConfig = Field(default_factory=DiscoveryConfig)
    screenshots: ScreenshotsConfig = Field(default_factory=ScreenshotsConfig)
    powerpoint: PowerPointConfig = Field(default_factory=PowerPointConfig)
