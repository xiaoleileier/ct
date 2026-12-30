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
      label: 'Primary',
      api_key: key,
      uri_base: normalize_uri_base(config_value('CAPTAIN_OPEN_AI_ENDPOINT')),
      model: config_value('CAPTAIN_OPEN_AI_MODEL').presence || default_model
    }
  end

  def parse_backup_providers(raw)
    list = case raw
           when Array then raw
           when String
             raw.strip.present? ? JSON.parse(raw) : []
           else
             []
           end
    return [] unless list.is_a?(Array)

    list.filter_map do |item|
      next unless item.is_a?(Hash)

      api_key = (item['api_key'] || item[:api_key]).to_s.strip
      next if api_key.blank?

      {
        'name' => (item['name'] || item[:name]).to_s.strip,
        'api_key' => api_key,
        'model' => (item['model'] || item[:model]).to_s.strip,
        'endpoint' => (item['endpoint'] || item[:endpoint]).to_s.strip
      }
    end
  rescue JSON::ParserError
    []
  end

  def raw_backup_providers
    record = InstallationConfig.find_by(name: 'CAPTAIN_OPEN_AI_BACKUP_PROVIDERS')
    return parse_backup_providers(record.value) if record.present?

    legacy_key = config_value('CAPTAIN_OPEN_AI_BACKUP_API_KEY')
    return [] if legacy_key.blank?

    [{
      'name' => '',
      'api_key' => legacy_key,
      'model' => config_value('CAPTAIN_OPEN_AI_BACKUP_MODEL').to_s,
      'endpoint' => config_value('CAPTAIN_OPEN_AI_BACKUP_ENDPOINT').to_s
    }]
  end

  def backup_configs(default_model: OpenAiConstants::DEFAULT_MODEL)
    primary_model = config_value('CAPTAIN_OPEN_AI_MODEL').presence || default_model
    raw_backup_providers.each_with_index.map do |item, idx|
      {
        role: :backup,
        label: item['name'].presence || "Backup ##{idx + 1}",
        api_key: item['api_key'],
        uri_base: normalize_uri_base(item['endpoint']),
        model: item['model'].presence || primary_model
      }
    end
  end

  def backup_config(default_model: OpenAiConstants::DEFAULT_MODEL)
    backup_configs(default_model: default_model).first
  end

  def ordered_providers(api_key: nil, default_model: OpenAiConstants::DEFAULT_MODEL)
    primary = primary_config(api_key: api_key, default_model: default_model)
    backups = backup_configs(default_model: default_model)
    return [primary].compact if backups.empty?
    return backups if primary.nil?

    primary_down? ? backups + [primary] : [primary] + backups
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

  def attempt(provider, has_fallback)
    usage = Current.captain_usage
    return yield unless usage&.dig(:deadline)

    usage[:in_attempt] = true
    Widget::SupportMetrics.visitor_event('ai_requests')
    Widget::SupportMetrics.visitor_event('ai_fallback') if provider[:role] == :backup
    remaining = usage[:deadline] - Process.clock_gettime(Process::CLOCK_MONOTONIC)
    raise Timeout::Error if remaining <= 0

    result = has_fallback && !usage[:tool_started] ? Timeout.timeout(remaining * 0.6) { yield } : yield
    usage[:in_attempt] = false
    Widget::SupportMetrics.visitor_event('ai_success') unless error_response?(result)
    result
  end

  def with_provider(api_key: nil, default_model: OpenAiConstants::DEFAULT_MODEL)
    providers = ordered_providers(api_key: api_key, default_model: default_model)
    raise StandardError, 'CAPTAIN_OPEN_AI_API_KEY is not configured' if providers.empty?

    last_error = nil
    last_error_response = nil

    providers.each_with_index do |provider, idx|
      has_fallback = idx < providers.size - 1
      result = attempt(provider, has_fallback) { yield(provider) }

      if error_response?(result)
        return result if Current.captain_usage&.dig(:tool_started)

        handle_provider_failure(provider, 'API error', has_fallback: has_fallback)
        last_error_response = result
        next if has_fallback

        return result
      end

      handle_provider_success(provider)
      return result
    rescue StandardError => e
      raise if Current.captain_usage&.dig(:tool_started)

      handle_provider_failure(provider, e.class.name, has_fallback: has_fallback)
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
      Rails.logger.warn "[Captain Failover] #{provider[:label]} failed (#{reason}), trying next API"
    end
  end
end
