# frozen_string_literal: true

require 'openai'

class Llm::FailoverClient
  def initialize(api_key: nil, default_model: OpenAiConstants::DEFAULT_MODEL, request_timeout: 180)
    @api_key = api_key
    @default_model = default_model
    @request_timeout = request_timeout
  end

  def chat(parameters:)
    Llm::OpenAiFailover.with_provider(api_key: @api_key, default_model: @default_model) do |provider|
      params = parameters.dup
      params[:model] = provider[:model] if provider[:role] == :backup || params[:model].blank?
      client = build_client(provider)
      block_given? ? yield(client, params) : client.chat(parameters: params)
    end
  end

  def embeddings(parameters:)
    Llm::OpenAiFailover.with_provider(api_key: @api_key, default_model: @default_model) do |provider|
      build_client(provider).embeddings(parameters: parameters)
    end
  end

  def files
    active_client.files
  end

  def audio
    active_client.audio
  end

  private

  def active_client
    provider = Llm::OpenAiFailover.ordered_providers(api_key: @api_key, default_model: @default_model).first
    raise StandardError, 'CAPTAIN_OPEN_AI_API_KEY is not configured' if provider.nil?

    build_client(provider)
  end

  def build_client(provider)
    OpenAI::Client.new(
      access_token: provider[:api_key],
      uri_base: provider[:uri_base],
      request_timeout: @request_timeout,
      log_errors: Rails.env.development?
    )
  end
end
