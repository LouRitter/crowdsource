module PersonaConstants
  # Persona keys
  BOOMER = :boomer
  AVERAGE_JOE = :average_joe
  ZOOMER_HACKER = :zoomer_hacker
  UX_FEEDBACK_AGENT = :ux_feedback_agent

  # Persona display names
  PERSONA_DISPLAY_NAMES = {
    BOOMER => "Boomer (Low Tech Literacy)",
    AVERAGE_JOE => "Average Andy (Standard User)",
    ZOOMER_HACKER => "Eliza (QA Engineer)",
    UX_FEEDBACK_AGENT => "UX Feedback Agent"
  }.freeze

  DEFAULT_PERSONA = AVERAGE_JOE
end
