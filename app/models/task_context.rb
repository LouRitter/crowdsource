class TaskContext
  attr_reader :goal, :goal_analysis, :verification_strategy, :success_criteria

  def initialize(goal:, goal_analysis:, verification_strategy: nil)
    @goal = goal
    @goal_analysis = goal_analysis
    @verification_strategy = verification_strategy
    @success_criteria = goal_analysis["success_criteria"] || []
  end

  def action_type
    @goal_analysis["action_type"]
  end

  def context_type
    @goal_analysis["context_type"]
  end

  def requires_detail_page?
    @goal_analysis["requires_detail_page"] == true
  end

  def key_phrases
    @goal_analysis["key_phrases"] || []
  end

  def completion_signals
    @goal_analysis["completion_signals"] || []
  end
end

