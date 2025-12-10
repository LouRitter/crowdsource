class OpenAIClient
  @client = nil

  class << self
    def client
      @client ||= OpenAI::Client.new(access_token: ENV.fetch("OPENAI_API_KEY"))
    end
  end
end




