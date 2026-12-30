# Store only device hints and locale; recompute categories from still-visible messages.
class Captain::Conversation::Memory
  TOPICS = { '套餐' => /套餐|订阅/, '余额' => /余额/, '到期' => /到期|过期/, '流量' => /流量/,
             '账户' => /账号|账户/, '支付' => /订单|付款|支付/, '节点' => /节点/, '连接' => /连接|连不上/, '速度' => /速度|网速/ }.freeze
  STEPS = { '重启' => /重启/, '切换节点' => /切换节点|换过节点|换节点/, '刷新订阅' => /更新订阅|刷新订阅|刷新过订阅/,
            '重新导入' => /重新导入/, '升级客户端' => /更新客户端|升级客户端/ }.freeze

  def initialize(chat)
    @chat = chat
    @link = chat.contact_inbox
  end

  def context
    @context ||= begin
      result = { current: summarize(@chat) }
      if @link&.hmac_verified? && @link.contact_id == @chat.contact_id
        previous = @link.conversations.where(account_id: @chat.account_id, inbox_id: @chat.inbox_id, contact_id: @chat.contact_id)
                        .where('id < ?', @chat.id).reorder(id: :desc).first
        result[:previous] = summarize(previous).merge(status: previous.status, device: device(previous)) if previous
        device(@chat, save: true)
      end
      result
    end
  end

  def self.similar?(left, right)
    normalize = lambda do |value|
      value.to_s.downcase.gsub(/您好|请您|请先|建议您|您可以|尝试|一下|然后|再试试|[[:punct:][:space:]]/, '')
           .gsub(/更新订阅/, '刷新订阅').gsub(/更换节点/, '切换节点')
    end
    a, b = [left, right].map(&normalize)
    return false if [a.size, b.size].min < 6 || a.scan(/\d+/) != b.scan(/\d+/)
    return true if a == b

    x, y = [a, b].map { |s| s.chars.each_cons(2).to_set }
    2.0 * (x & y).size / (x.size + y.size) >= 0.82
  end

  private

  def device(chat, save: false)
    key = "captain:device:#{chat.account_id}:#{@link.id}:#{chat.contact_id}:#{chat.id}"
    return JSON.parse(Redis::Alfred.get(key) || '{}') unless save

    hints = chat.contact.custom_attributes.to_h.slice('device_platform', 'app_version')
    hints['locale'] = chat.language.presence || chat.additional_attributes&.dig('browser_language')
    hints.select! { |_, v| v.is_a?(String) && v.match?(/\A[[:alnum:] ._-]{1,24}\z/) && Captain::Redaction.clean(v) == v }
    Redis::Alfred.setex(key, hints.to_json, 30.days.to_i) if hints.any?
  rescue StandardError
    {}
  end

  def summarize(chat)
    rows = chat.messages.where(private: false, message_type: [:incoming, :outgoing])
               .where("content_attributes ->> 'deleted' IS DISTINCT FROM 'true'")
               .reorder(id: :desc).limit(120)
               .pluck(:message_type, Arel.sql('LEFT(content, 500)'), Arel.sql("content_attributes ->> 'captain_feedback'"))
    texts = rows.filter_map { |kind, text, _| Captain::Redaction.clean(text) if kind == 'incoming' }
    tried = texts.select { |s| s.match?(/已|过了|试过|换过|刷新过|重启过/) && !s.match?(/还没|未尝试|没有试/) }
    result = texts.find do |s|
      !s.match?(/吗|是否|如果|[?？]|还没恢复|没有恢复/) && s.match?(/没解决|未解决|仍然不行|还是不行|已解决|恢复正常|可以用了/)
    end
    unresolved = result&.match?(/没解决|未解决|仍然不行|还是不行/)
    outcome = result && (unresolved ? '访客反馈未解决' : '访客反馈已恢复')
    { topics: matching(TOPICS, texts), older_topics: matching(TOPICS, rows.drop(24).filter_map { |k, t, _| t if k == 'incoming' }),
      attempted: matching(STEPS, tried), outcome: outcome, feedback: rows.map(&:last).find { |v| %w[yes no].include?(v) },
      effective: result&.match?(/后(?:就)?(?:恢复正常|可以用了|已解决)/) ? matching(STEPS, [result]) : [],
      next_step: unresolved ? '避免重复操作，转人工核实' : '先确认当前状态' }.compact
  end

  def matching(patterns, texts)
    patterns.filter_map { |name, pattern| name if texts.any? { |text| pattern.match?(text.to_s) } }
  end
end
