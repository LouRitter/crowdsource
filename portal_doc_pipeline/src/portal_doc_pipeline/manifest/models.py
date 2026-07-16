"""Typed models for the resolved capture plan and the machine-readable run outputs."""

from __future__ import annotations

from datetime import datetime

from pydantic import BaseModel, ConfigDict, Field

from portal_doc_pipeline.inventory.models import SelectorDefinition


class StrictModel(BaseModel):
    model_config = ConfigDict(extra="forbid")


class ScreenshotDefinition(StrictModel):
    """One resolved unit of work for the screenshot executor: a page by itself, or a
    page with one interaction applied. Built by flattening the approved inventory in
    (group.order, page.order, interaction.order) sequence -- this is the single place
    that ordering and filenames are decided, so screenshot.py and build_deck.py agree.
    """

    group_name: str
    group_order: int
    page_id: str
    page_name: str
    page_order: int
    interaction_id: str | None = None
    interaction_name: str | None = None
    interaction_order: int | None = None
    url: str
    route: str
    full_page: bool
    ready_selector: SelectorDefinition | None = None
    mask_selectors: list[str] = Field(default_factory=list)
    relative_path: str  # e.g. "010-dashboard/020-dashboard-home--notifications-modal.png"

    @property
    def caption(self) -> str:
        if self.interaction_name:
            return f"{self.page_name} — {self.interaction_name}"
        return self.page_name


class ScreenshotResult(StrictModel):
    definition: ScreenshotDefinition
    status: str  # "captured" | "failed" | "skipped"
    attempt: int
    duration_ms: float
    error_category: str | None = None
    error_message: str | None = None
    debug_screenshot_path: str | None = None
    debug_html_path: str | None = None


class EnvironmentMetadata(StrictModel):
    name: str
    base_url: str


class BrowserMetadata(StrictModel):
    headless: bool
    viewport_width: int
    viewport_height: int
    device_scale_factor: float
    locale: str
    timezone_id: str


class RunManifest(StrictModel):
    run_id: str
    client_id: str
    pipeline_version: str
    git_commit: str | None
    generated_at: datetime
    environment: EnvironmentMetadata
    browser: BrowserMetadata
    screenshots: list[ScreenshotResult] = Field(default_factory=list)

    def successful(self) -> list[ScreenshotResult]:
        return [s for s in self.screenshots if s.status == "captured"]

    def failed(self) -> list[ScreenshotResult]:
        return [s for s in self.screenshots if s.status == "failed"]


class DeckBuildResult(StrictModel):
    output_path: str
    slide_count: int
    included: list[str] = Field(default_factory=list)
    excluded: list[str] = Field(default_factory=list)
