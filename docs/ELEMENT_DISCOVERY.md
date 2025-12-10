# Interactive Element Discovery System

## Overview

The Interactive Element Discovery System simulates human user behavior to find elements that aren't visible in an initial DOM scan. This includes:
- Elements hidden in Shadow DOM
- Elements revealed on hover/focus
- Dynamic elements loaded via keyboard shortcuts
- Nested dropdown menus
- Lazy-loaded content

## Architecture

### Core Components

1. **ElementDiscoveryService** (`app/services/element_discovery_service.rb`)
   - Main service that orchestrates multiple discovery strategies
   - Uses progressive interaction to reveal hidden elements
   - Site-agnostic approach that works across different implementations

2. **UiPatternMatcher** (`app/services/ui_pattern_matcher.rb`)
   - Recognizes common UI patterns (search, dropdowns, modals, etc.)
   - Suggests appropriate discovery strategies based on pattern type
   - Provides confidence scores for pattern matches

3. **Enhanced DOM Distiller** (`lib/dom_distiller.rb`)
   - Integrates discovery service into element extraction
   - Merges discovered elements with initial DOM scan
   - Formats discovered elements consistently

## Discovery Strategies

### 1. Shadow DOM Discovery
Finds elements hidden inside custom element Shadow DOMs:
- Scans all custom elements for shadow roots
- Queries interactive elements inside shadow DOM
- Works with open shadow DOM (declarative shadow DOM)

**Example**: `<mdn-search-button>` contains a button in its shadow root

### 2. Hover Reveal
Simulates hover events to reveal dropdown menus and tooltips:
- Identifies hoverable containers (menus, dropdowns)
- Triggers hover events
- Scans for newly revealed elements

**Example**: Navigation menus that expand on hover

### 3. Focus Reveal
Focuses on inputs to trigger autocomplete/dropdowns:
- Finds focusable elements (inputs, search boxes)
- Focuses each element
- Captures revealed dropdown/autocomplete options

**Example**: Search inputs that show suggestions on focus

### 4. Keyboard Shortcuts
Triggers common keyboard shortcuts to reveal search/modals:
- Ctrl+K / Cmd+K (search)
- `/` (search)
- Escape (close modals)
- Scans for revealed UI elements

**Example**: Command palette that opens with Ctrl+K

### 5. Progressive Clicks
Clicks containers to reveal nested elements:
- Tracks which containers have been clicked
- Scans for new elements after each click
- Useful for accordions and expandable sections

### 6. Scroll Reveal
Scrolls page to reveal lazy-loaded content:
- Progressively scrolls through page
- Captures elements as they come into viewport
- Useful for infinite scroll and lazy-loaded lists

## Usage

### Automatic Discovery (Integrated)

Discovery runs automatically during DOM extraction:

```ruby
# In DomDistiller.distill
elements = DomDistiller.distill(browser, use_interactive_discovery: true)
```

### Manual Discovery (On-Demand)

Use discovery service directly when elements aren't found:

```ruby
discovery_service = ElementDiscoveryService.new(browser)
discovered = discovery_service.discover_elements(
  strategies: [:shadow_dom, :hover_reveal, :keyboard_shortcuts]
)
```

### Pattern-Based Discovery

Use pattern matching to suggest strategies:

```ruby
element_attrs = { class: 'search-container', tag: 'div' }
strategies = UiPatternMatcher.suggest_discovery_strategy(element_attrs)
# Returns: [:shadow_dom, :keyboard_shortcuts, :focus_reveal]
```

## Integration Points

### DOM Distiller Integration

The distiller automatically runs discovery and merges results:

```ruby
def self.distill(browser, detect_patterns: true, use_interactive_discovery: true)
  raw_elements = extract_elements(browser)
  discovered_elements = [] # from discovery service
  merged_elements = merge_discovered_elements(raw_elements, discovered_elements)
  annotate_with_patterns(merged_elements)
end
```

### Agent Runner Integration

When an element isn't found, the agent runner can trigger discovery:

```ruby
# When click fails
if element_not_found
  discovered = ElementDiscoveryService.new(@browser).discover_elements(
    strategies: [:shadow_dom, :hover_reveal]
  )
  # Try again with discovered elements
end
```

## Common Patterns Handled

### Search Components
- Shadow DOM search buttons (e.g., MDN)
- Keyboard shortcut triggers (Ctrl+K)
- Search containers that reveal inputs on click

### Dropdown Menus
- Hover-activated menus
- Focus-activated autocomplete
- Click-activated dropdowns

### Navigation Menus
- Multi-level navigation
- Mobile menu toggles
- Expandable menu sections

### Modals & Dialogs
- Keyboard-triggered modals
- Overlay dialogs
- Popup forms

## Best Practices

1. **Start Non-Invasive**: Use shadow_dom discovery first (no side effects)
2. **Progressive Enhancement**: Only use interactive strategies when needed
3. **Timeout Handling**: All strategies have timeout/error handling
4. **Site-Agnostic**: Strategies work across different implementations
5. **Performance**: Limit number of interactions to avoid slowdowns

## Future Enhancements

- [ ] Visual element detection (OCR/screenshot analysis)
- [ ] Machine learning pattern recognition
- [ ] Caching discovered elements per site
- [ ] Custom strategy plugins
- [ ] Performance metrics and optimization

## Debugging

Enable debug logging to see discovery in action:

```ruby
Rails.logger.level = :debug
# Will log all discovery attempts and results
```


