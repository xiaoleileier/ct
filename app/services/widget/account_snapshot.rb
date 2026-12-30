require 'net/http'

# Only administrators of the deployment configure endpoints, one per inbox.
class Widget::AccountSnapshot
  FIELDS = %w[plan balance used_traffic total_traffic remaining_traffic traffic_percent expire_time account_status site_name
              reset_day device_limit plan_id auto_renewal latest_order_status pending_orders open_tickets].freeze

  def initialize(contact_inbox)
    @link = contact_inbox
    @identifier = @link.contact.identifier if @link&.hmac_verified?
  end

  def fetch(force: false)
    return {} unless @link&.hmac_verified? && @identifier.present? && endpoint.present? && token.present?

    cached = JSON.parse(Redis::Alfred.get(cache_key) || '{}')
    age = Time.current.to_i - cached.fetch('timestamp', 0)
    return cached['data'] if cached['data'] && age < (force ? 5 : ttl)

    unless Redis::Alfred.set("#{cache_key}:refresh", 1, nx: true, ex: 5)
      return {} unless cached['data']

      return cached['data'].merge('stale' => true)
    end

    refresh
  rescue StandardError => e
    Rails.logger.warn("Account lookup failed: #{e.class}")
    Widget::SupportMetrics.record(@link.inbox_id, 'lookup_failed')
    return {} unless cached.is_a?(Hash) && cached['data'] && age && age < ttl + 300

    cached['data'].merge('stale' => true)
  end

  private

  def endpoint
    ENV["WIDGET_ACCOUNT_URL_#{@link.inbox_id}"]
  end

  def token
    ENV["WIDGET_ACCOUNT_TOKEN_#{@link.inbox_id}"]
  end

  def ttl
    ENV.fetch('WIDGET_ACCOUNT_TTL', '60').to_i.clamp(5, 3600)
  end

  def cache_key
    "widget:profile:#{@link.inbox_id}:#{Digest::SHA256.hexdigest([endpoint, @identifier].to_json)}"
  end

  def refresh
    uri = URI.parse(endpoint)
    raise ArgumentError unless uri.is_a?(URI::HTTPS) && uri.userinfo.nil?

    request = Net::HTTP::Post.new(uri, 'Authorization' => "Bearer #{token}", 'Content-Type' => 'application/json')
    request.body = { identifier: @identifier, inbox_id: @link.inbox_id }.to_json
    response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 1, read_timeout: 2, write_timeout: 2) do |http|
      http.request(request)
    end
    raise ArgumentError unless response.is_a?(Net::HTTPSuccess) && response.body.bytesize <= 16_384

    result = JSON.parse(response.body)
    raise ArgumentError unless result['identifier'] == @identifier

    data = result.slice(*FIELDS).select do |_, value|
      value.is_a?(Numeric) || (value.is_a?(String) && value.present? && value.size <= 100 && !value.match?(%r{[[:cntrl:]@<>{}]|://}))
    end
    raise ArgumentError if data.empty?

    data['last_sync_at'] = Time.current.iso8601
    Redis::Alfred.setex(cache_key, { data: data, timestamp: Time.current.to_i }.to_json, ttl + 300)
    Widget::SupportMetrics.record(@link.inbox_id, 'lookup_ok')
    data
  end
end
