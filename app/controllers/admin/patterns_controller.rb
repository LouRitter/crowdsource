module Admin
  class PatternsController < ApplicationController
    http_basic_authenticate_with name: ENV.fetch("ADMIN_USERNAME", "admin"),
                                  password: ENV.fetch("ADMIN_PASSWORD", "password")

    before_action :set_pattern, only: [:show, :edit, :update, :destroy]

    def index
      @patterns = UiPattern.includes(:pattern_sources).order(created_at: :desc)
    end

    def show
    end

    def new
      @pattern = UiPattern.new
    end

    def create
      if params[:urls].present?
        create_from_urls
      else
        create_manually
      end
    end

    def edit
    end

    def update
      if @pattern.update(pattern_params)
        redirect_to admin_pattern_path(@pattern), notice: "Pattern updated successfully"
      else
        render :edit, status: :unprocessable_entity
      end
    end

    def destroy
      @pattern.destroy
      redirect_to admin_patterns_path, notice: "Pattern deleted successfully"
    end

    private

    def set_pattern
      @pattern = UiPattern.find(params[:id])
    end

    def create_from_urls
      topic = params[:topic]
      urls = params[:urls].split("\n").map(&:strip).reject(&:blank?)

      if topic.blank? || urls.empty?
        flash.now[:alert] = "Topic and at least one URL are required"
        @pattern = UiPattern.new
        render :new, status: :unprocessable_entity
        return
      end

      synthesizer = PatternHunter::PatternSynthesizer.new(topic, urls)
      result = synthesizer.synthesize

      if result[:success]
        redirect_to admin_pattern_path(result[:pattern]), notice: "Pattern learned successfully from #{urls.length} sources"
      else
        flash.now[:alert] = "Failed to synthesize pattern: #{result[:error]}"
        @pattern = UiPattern.new
        render :new, status: :unprocessable_entity
      end
    end

    def create_manually
      @pattern = UiPattern.new(pattern_params)

      if @pattern.save
        redirect_to admin_pattern_path(@pattern), notice: "Pattern created successfully"
      else
        render :new, status: :unprocessable_entity
      end
    end

    def pattern_params
      params.require(:ui_pattern).permit(
        :name,
        :category,
        :detection_rules,
        structure_markers: {},
        literacy_cues: {}
      )
    end
  end
end




