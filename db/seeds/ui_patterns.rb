# Common UI Patterns Seed Data

ui_patterns = [
  {
    name: "Search Input",
    category: "search",
    structure_markers: {
      tags: ["input"],
      roles: ["search", "searchbox"],
      classes: ["search", "searchbox", "search-input", "search-field"]
    },
    literacy_cues: {
      explicit: ["search", "find", "query", "lookup"],
      implicit: ["🔍", "magnifying", "glass"]
    },
    detection_rules: {
      required_attributes: ["type='search' OR placeholder CONTAINS 'search' OR aria-label CONTAINS 'search'"],
      context: "Usually in header or navigation"
    }
  },
  {
    name: "Submit Button",
    category: "action",
    structure_markers: {
      tags: ["button", "input"],
      roles: ["button"],
      classes: ["btn", "button", "submit"]
    },
    literacy_cues: {
      explicit: ["submit", "send", "go", "search", "enter"],
      implicit: ["→", "➔", "▶"]
    },
    detection_rules: {
      required_attributes: ["type='submit' OR near input element"],
      context: "Usually near form inputs"
    }
  },
  {
    name: "Navigation Menu",
    category: "navigation",
    structure_markers: {
      tags: ["nav", "ul", "div"],
      roles: ["navigation", "menu"],
      classes: ["nav", "menu", "navigation"]
    },
    literacy_cues: {
      explicit: ["menu", "navigation", "nav"],
      implicit: ["☰", "≡", "hamburger"]
    },
    detection_rules: {
      required_attributes: ["contains multiple links OR has menu role"],
      context: "Usually in header or sidebar"
    }
  },
  {
    name: "Dropdown Select",
    category: "input",
    structure_markers: {
      tags: ["select"],
      roles: ["listbox", "combobox"],
      classes: ["select", "dropdown"]
    },
    literacy_cues: {
      explicit: ["select", "choose", "pick"],
      implicit: ["▼", "▾", "dropdown"]
    },
    detection_rules: {
      required_attributes: ["has options OR combobox role"],
      context: "Form inputs or filters"
    }
  },
  {
    name: "Primary Action Button",
    category: "action",
    structure_markers: {
      tags: ["button", "a"],
      roles: ["button"],
      classes: ["btn-primary", "primary", "cta", "action"]
    },
    literacy_cues: {
      explicit: ["buy", "purchase", "add", "create", "save", "continue"],
      implicit: []
    },
    detection_rules: {
      required_attributes: ["prominent styling OR primary class"],
      context: "Call-to-action buttons"
    }
  },
  {
    name: "Link Navigation",
    category: "navigation",
    structure_markers: {
      tags: ["a"],
      roles: ["link"],
      classes: ["link", "nav-link"]
    },
    literacy_cues: {
      explicit: [],
      implicit: []
    },
    detection_rules: {
      required_attributes: ["href attribute not starting with #"],
      context: "Navigation between pages"
    }
  },
  {
    name: "Text Input",
    category: "input",
    structure_markers: {
      tags: ["input", "textarea"],
      roles: ["textbox"],
      classes: ["input", "text-field"]
    },
    literacy_cues: {
      explicit: [],
      implicit: []
    },
    detection_rules: {
      required_attributes: ["type='text' OR type='email' OR textarea"],
      context: "Form data entry"
    }
  },
  {
    name: "Pagination Control",
    category: "navigation",
    structure_markers: {
      tags: ["button", "a"],
      roles: ["navigation"],
      classes: ["pagination", "pager", "page"]
    },
    literacy_cues: {
      explicit: ["next", "previous", "prev", "page", "more"],
      implicit: ["←", "→", "«", "»"]
    },
    detection_rules: {
      required_attributes: ["contains next/prev text OR pagination class"],
      context: "List or grid navigation"
    }
  },
  {
    name: "Modal Dialog",
    category: "container",
    structure_markers: {
      tags: ["dialog", "div"],
      roles: ["dialog", "alertdialog"],
      classes: ["modal", "dialog", "popup"]
    },
    literacy_cues: {
      explicit: ["dialog", "popup", "modal"],
      implicit: []
    },
    detection_rules: {
      required_attributes: ["role='dialog' OR modal class"],
      context: "Overlay content"
    }
  },
  {
    name: "Filter Control",
    category: "input",
    structure_markers: {
      tags: ["select", "input", "button"],
      roles: ["listbox", "button"],
      classes: ["filter", "sort", "refine"]
    },
    literacy_cues: {
      explicit: ["filter", "sort", "refine", "by"],
      implicit: []
    },
    detection_rules: {
      required_attributes: ["filter/sort in label OR class"],
      context: "Data filtering UI"
    }
  }
]

ui_patterns.each do |pattern_data|
  UiPattern.find_or_create_by(name: pattern_data[:name]) do |pattern|
    pattern.category = pattern_data[:category]
    pattern.structure_markers = pattern_data[:structure_markers]
    pattern.literacy_cues = pattern_data[:literacy_cues]
    pattern.detection_rules = pattern_data[:detection_rules]
  end
end

puts "✅ Seeded #{ui_patterns.length} UI patterns"




