class TestScenariosController < ApplicationController
  include PersonaConstants

  def index
    @scenarios = TestScenarios::SCENARIOS
    @personas = PersonaConstants::PERSONA_DISPLAY_NAMES
  end

  def run
    site_key = params[:site_key]&.to_sym
    scenario_id = params[:scenario_id]
    persona_key = params[:persona_key]&.to_sym || PersonaConstants::DEFAULT_PERSONA

    scenario = TestScenarios.get_scenario(site_key, scenario_id)

    unless scenario
      render json: { error: "Scenario not found" }, status: :not_found
      return
    end

    # Run the test scenario
    begin
      runner = AgentRunner.new(
        url: scenario[:url],
        goal: scenario[:goal],
        persona_key: persona_key
      )
      results = runner.run

      render json: {
        success: true,
        results: {
          persona: results[:persona],
          goal: results[:goal],
          url: results[:url],
          final_status: results[:final_status],
          total_steps: results[:total_steps],
          steps: results[:steps],
          thought_history: results[:thought_history]
        }
      }
    rescue => e
      render json: {
        success: false,
        error: e.message,
        backtrace: e.backtrace.first(5)
      }, status: :internal_server_error
    end
  end

  def show_scenario
    site_key = params[:site_key]&.to_sym
    scenario_id = params[:scenario_id]

    scenario = TestScenarios.get_scenario(site_key, scenario_id)

    if scenario
      render json: { success: true, scenario: scenario }
    else
      render json: { success: false, error: "Scenario not found" }, status: :not_found
    end
  end

end

