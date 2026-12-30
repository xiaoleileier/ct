# Only a public customer question and subsequent human resolution can become a draft.
class Captain::Conversation::LearningSample
  SENSITIVE = %r{[@＠:/\\<>]|(?:\d[\s().-]*){5}|[a-z0-9_-]{16}|(?:\w+\.)+[a-z]{2,}\b|订单号|密码|验证码|身份证|密钥|收款|住址|手机号|token|secret|password}i
  UNRESOLVED = /没解决|没好|还是不行|依然不行|仍然不行|未解决|没用|无效|not (?:fixed|working)|still broken/i
  CONFIRMED = /\A(?:谢谢|好的|解决了|已解决|可以了|好了|恢复了|thanks|fixed|works now)[！!。.，,\s]*\z/i

  def initialize(conversation)
    @conversation = conversation
    contact = conversation.contact
    identifiers = contact.custom_attributes.to_h.values_at('user_id', 'telegram_id', 'latest_order_no', 'login_name', 'login_email')
    @identifiers = [contact.name, contact.identifier, contact.email, contact.phone_number, *identifiers].compact.map(&:to_s).reject(&:blank?)
  end

  def safe?(value)
    value.is_a?(String) && value.present? && !value.match?(SENSITIVE) && Captain::Redaction.clean(value) == value &&
      @identifiers.none? { |id| value.downcase.include?(id.downcase) }
  end

  def transcript
    return unless @conversation.resolved?

    messages = @conversation.messages.chat.where(message_type: [:incoming, :outgoing])
                            .where("content_attributes ->> 'deleted' IS DISTINCT FROM 'true'").reorder(id: :desc).limit(40).to_a.reverse
    last = messages.rindex { |m| human?(m) }
    return unless last
    return if messages.drop(last + 1).any? { |m| !m.incoming? || !m.content.to_s.strip.match?(CONFIRMED) }

    messages = messages.take(last + 1)
    question = messages.rindex { |m| m.incoming? && m.content.to_s.length >= 3 && !m.content.match?(UNRESOLVED) && !m.content.match?(CONFIRMED) }
    return unless question

    @correction = messages.drop(question).any? { |m| m.sender_type == 'Captain::Assistant' }
    sample = messages.drop(question).select { |m| m.incoming? || human?(m) }
    return unless sample.all? { |m| safe?(m.content) && m.content.length <= 1200 && m.content_type == 'text' }
    return unless sample.any? { |m| human?(m) && m.content.length >= 6 && !m.content.match?(/稍等|已转交|正在处理|等待回复/) }

    sample.map { |m| { role: m.incoming? ? 'customer' : 'human', text: m.content } }.to_json
  end

  def correction?
    @correction
  end

  private

  def human?(message)
    message.outgoing? && message.sender_type == 'User' && message.sender_id.present? && !message.content_attributes['automation_rule_id']
  end
end
