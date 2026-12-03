# frozen_string_literal: true

module Llm::OpenAiFailover
  COOLDOWN_SECONDS = 300

  module_function

  def normalize_uri_base(endpoint)
    cleaned = endpoint.to_s.strip.chomp('/').sub(%r{/chat/completions\z}, '')
    cleaned = OpenAiConstants::DEFAULT_ENDPOINT if cleaned.blank?
    cleaned.end_with?('/v1') ? cleaned : "#{cleaned}/v1"
  end

  def primary_config(api_key: nil, default_model: OpenAiConstants::DEFAULT_MODEL)
    key = api_key.presence || config_value('CAPTAIN_OPEN_AI_API_KEY')
    return nil if key.blank?

    {
      role: :primary,
      api_key: key,
      uri_base: normalize_uri_base(config_value('CAPTAIN_OPEN_AI_ENDPOINT')),
      model: config_value('CAPTAIN_OPEN_AI_MODEL').presence || default_model
    }
  end

  def backup_config(default_model: OpenAiConstants::DEFAULT_MODEL)
    key = config_value('CAPTAIN_OPEN_AI_BACKUP_API_KEY')
    return nil if key.blank?

    primary_model = config_value('CAPTAIN_OPEN_AI_MODEL').presence || default_model
    {
      role: :backup,
      api_key: key,
      uri_base: normalize_uri_base(config_value('CAPTAIN_OPEN_AI_BACKUP_ENDPOINT')),
      model: config_value('CAPTAIN_OPEN_AI_BACKUP_MODEL').presence || primary_model
    }
  end

  def ordered_providers(api_key: nil, default_model: OpenAiConstants::DEFAULT_MODEL)
    primary = primary_config(api_key: api_key, default_model: default_model)
    backup = backup_config(default_model: default_model)
    providers = [primary, backup].compact
    return providers if providers.size < 2

    primary_down? ? [backup, primary] : [primary, backup]
  end

  def primary_down?
    Redis::Alfred.exists?(Redis::Alfred::CAPTAIN_PRIMARY_API_DOWN)
  rescue StandardError => e
    Rails.logger.warn "[Captain Failover] Redis check failed: #{e.message}"
    false
  end

  def mark_primary_down!(reason = nil)
    Redis::Alfred.set(Redis::Alfred::CAPTAIN_PRIMARY_API_DOWN, Time.current.to_i.to_s, ex: COOLDOWN_SECONDS)
    Rails.logger.warn "[Captain Failover] Primary API marked down for #{COOLDOWN_SECONDS}s (#{reason})"
  rescue StandardError => e
    Rails.logger.warn "[Captain Failover] Redis write failed: #{e.message}"
  end

  def reset_primary_status!
    Redis::Alfred.delete(Redis::Alfred::CAPTAIN_PRIMARY_API_DOWN)
  rescue StandardError => e
    Rails.logger.warn "[Captain Failover] Redis delete failed: #{e.message}"
  end

  def with_provider(api_key: nil, default_model: OpenAiConstants::DEFAULT_MODEL)
    providers = ordered_providers(api_key: api_key, default_model: default_model)
    raise StandardError, 'CAPTAIN_OPEN_AI_API_KEY is not configured' if providers.empty?

    last_error = nil
    last_error_response = nil

    providers.each_with_index do |provider, idx|
      has_fallback = idx < providers.size - 1
      result = yield(provider)

      if error_response?(result)
        handle_provider_failure(provider, result['error'], has_fallback: has_fallback)
        last_error_response = result
        next if has_fallback

        return result
      end

      handle_provider_success(provider)
      return result
    rescue StandardError => e
      handle_provider_failure(provider, e.message, has_fallback: has_fallback)
      last_error = e
      raise unless has_fallback
    end

    return last_error_response if last_error_response

    raise last_error
  end

  def config_value(name)
    InstallationConfig.find_by(name: name)&.value.to_s.strip.presence
  end

  def error_response?(result)
    result.is_a?(Hash) && result['error'].present?
  end

  def handle_provider_success(provider)
    return unless provider[:role] == :primary && primary_down?

    reset_primary_status!
    Rails.logger.info '[Captain Failover] Primary API recovered, switched back to primary'
  end

  def handle_provider_failure(provider, reason, has_fallback:)
    if provider[:role] == :primary
      mark_primary_down!(reason) if has_fallback
      Rails.logger.warn "[Captain Failover] Primary API failed (#{reason}), switching to backup API" if has_fallback
    elsif has_fallback
      Rails.logger.warn "[Captain Failover] Backup API failed (#{reason}), retrying primary API"
    end
  end
end
