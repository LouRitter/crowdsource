"""Typed models for the discovery inventory: the human-reviewable description of what
pages and UI states should be captured.

Resolution preference order for ``SelectorDefinition`` (most to least stable):
test_id -> role+name -> label -> id -> css -> xpath. See ``browser.selectors.resolve``.
"""

from __future__ import annotations

from datetime import datetime

from pydantic import BaseModel, ConfigDict, Field, model_validator


class StrictModel(BaseModel):
    model_config = ConfigDict(extra="forbid")


class SelectorDefinition(StrictModel):
    test_id: str | None = None
    role: str | None = None
    name: str | None = None
    label: str | None = None
    id: str | None = None
    css: str | None = None
    xpath: str | None = None
    text: str | None = None

    @model_validator(mode="after")
    def _at_least_one_strategy(self) -> "SelectorDefinition":
        if not any(
            [self.test_id, self.role, self.label, self.id, self.css, self.xpath, self.text]
        ):
            raise ValueError("SelectorDefinition requires at least one selection strategy")
        if self.role and not self.name:
            raise ValueError("SelectorDefinition with 'role' should also specify 'name'")
        return self

    def describe(self) -> str:
        parts = []
        for field_name in ("test_id", "role", "label", "id", "css", "xpath", "text"):
            value = getattr(self, field_name)
            if value is not None:
                extra = f"[name={self.name}]" if field_name == "role" and self.name else ""
                parts.append(f"{field_name}={value}{extra}")
        return " or ".join(parts)


class ActionType(str):
    CLICK = "click"
    HOVER = "hover"
    FILL = "fill"
    SELECT_OPTION = "select_option"
    PRESS = "press"


class ActionDefinition(StrictModel):
    type: str
    selector: SelectorDefinition
    value: str | None = None


class WaitForDefinition(StrictModel):
    role: str | None = None
    name: str | None = None
    selector: SelectorDefinition | None = None
    state: str = "visible"
    timeout_ms: int | None = None


class InteractionDefinition(StrictModel):
    id: str
    name: str
    order: int
    action: ActionDefinition
    wait_for: WaitForDefinition | None = None
    reset: ActionDefinition | None = None
    enabled: bool = True
    override_blocklist: bool = False
    notes: str | None = None


class PageDefinition(StrictModel):
    id: str
    name: str
    order: int
    url: str
    discovered_from: str | None = None
    breadcrumb: str | None = None
    heading: str | None = None
    enabled: bool = True
    ready_selector: SelectorDefinition | None = None
    interactions: list[InteractionDefinition] = Field(default_factory=list)


class GroupDefinition(StrictModel):
    name: str
    order: int
    pages: list[PageDefinition] = Field(default_factory=list)


class InventoryDocument(StrictModel):
    client: str
    base_url: str
    generated_at: datetime
    groups: list[GroupDefinition] = Field(default_factory=list)

    def sorted_groups(self) -> list[GroupDefinition]:
        return sorted(self.groups, key=lambda g: (g.order, g.name))

    def iter_pages(self):
        for group in self.sorted_groups():
            for page in sorted(group.pages, key=lambda p: (p.order, p.id)):
                yield group, page


class ReviewItem(StrictModel):
    type: str
    page: str | None = None
    description: str
    suggested_action: str | None = None
    severity: str = "info"


class ReviewItemsDocument(StrictModel):
    review_items: list[ReviewItem] = Field(default_factory=list)
