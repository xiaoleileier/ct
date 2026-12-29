class Llm::BaseOpenAiService
  DEFAULT_MODEL = 'gpt-4o-mini'.freeze

  def initialize
    raise 'CAPTAIN_OPEN_AI_API_KEY is not configured' if Llm::OpenAiFailover.ordered_providers(default_model: DEFAULT_MODEL).empty?

    timeout = ENV.fetch('CAPTAIN_REQUEST_TIMEOUT', '180').to_i.clamp(5, 300)
    @client = Llm::FailoverClient.new(default_model: DEFAULT_MODEL, request_timeout: timeout)
    setup_model
  rescue StandardError => e
    raise "Failed to initialize OpenAI client: #{e.message}"
  end

  private

  def setup_model
    config_value = InstallationConfig.find_by(name: 'CAPTAIN_OPEN_AI_MODEL')&.value
    @model = (config_value.presence || DEFAULT_MODEL)
  end
end
