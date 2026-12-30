class Captain::Conversation::ReplyPolicy
  ESCALATE = /转人工|找客服|人工客服|真人客服|^人工[！!。]?$|退款|扣款异常|重复扣款|支付失败|未到账|没到账|封禁|投诉|还是不行|没有解决|human agent|live agent|talk to an agent|refund|盗号|修改邮箱|重置密码|解绑/i

  attr_reader :exact_source_id

  def initialize(conversation, trigger = nil)
    @conversation = conversation
    @link = conversation.contact_inbox
    @trigger = trigger
    @text = trigger&.content.to_s.strip
  end

  def payment?
    @text.match?(Captain::Conversation::AccountDiagnosis::PAYMENT)
  end

  def escalate?
    return true if payment? || @text.match?(/太失望|气死|太差了|垃圾客服|一直没解决|别再重复|没用啊|答非所问|非常生气|frustrated|terrible service/i)
    return true if @text.match?(ESCALATE)
    return true if @text.present? && recent_questions == [@text] * 3

    unanswered.any? { |question| question.to_s.match?(ESCALATE) || question.to_s.match?(Captain::Conversation::AccountDiagnosis::PAYMENT) }
  end

  def local_reply
    return if @trigger.attachments.present? || unanswered.size > 1
    return '您好，请问有什么可以帮您？' if @text.match?(/\A(?:你好|您好|在吗|在么)[！!？?。]*\z/)

    reported = snapshot.empty? ? reported_profile : {}
    Captain::Conversation::AccountDiagnosis.new(@text, snapshot, reported).reply || exact_faq
  end

  def order_status
    return unless payment? && !snapshot['stale']

    snapshot['latest_order_status'].presence
  end

  def profile
    contact = @conversation.contact
    return {} unless contact && @link && @link.contact_id == contact.id
    return {} unless @link.hmac_verified? || !contact.contact_inboxes.where.not(id: @link.id).exists?

    reported = contact.custom_attributes || {}
    data = snapshot['stale'] ? {} : (snapshot.presence || reported_profile)
    device = reported.slice('device_platform', 'app_version', 'device_name')
    diagnostics = (@conversation.custom_attributes || {}).slice('connection_status', 'proxy_mode', 'diagnostic_code')
    { email: contact.email, custom_attributes: data, source: source, memory: memory, device: diagnostics.merge(device) }
  end

  def summary
    lines = recent_questions.reverse.map do |question|
      Captain::Redaction.clean(question).squish.truncate(130)
    end
    reason = payment? ? '支付或订单核实' : '需要人工继续处理'
    reason += " · 最近订单状态（不一定是本次付款）：#{order_status}" if order_status
    current = memory[:current]
    steps = current[:attempted]
    reason += " · 问题：#{current[:topics].join('、')}" if current[:topics].any?
    reason += " · #{current[:next_step]}"
    if (last = memory[:previous])
      reason += " · 上次：#{last[:topics].join('、')} #{last[:outcome]} #{last[:device].values.join(' ')}"
    end
    reason += " · 已尝试：#{steps.join('、')}" if steps.any?
    "转人工 · #{reason}\n#{lines.join("\n")}".truncate(500)
  end

  private

  # Cache only a match ID, never generated replies or a customer's profile.
  def exact_faq
    return unless ENV['CAPTAIN_EXACT_FAQ'] == 'true' && @text.length.between?(3, 120)
    return if @text.match?(%r{@|://|\d{5,}|余额|账号|账户|订单|我的})

    assistant = @conversation.inbox.captain_assistant
    scope = Captain::AssistantResponse.where(account_id: @conversation.account_id, assistant_id: assistant.id, status: 1,
                                             documentable_type: [nil, 'User'], question: @text)
    key = "captain:faq:#{assistant.id}:#{Digest::SHA256.hexdigest(@text)}"
    id = Rails.cache.fetch(key, expires_in: 60.seconds, skip_nil: true) { scope.pick(:id) }
    answer = scope.where(id: id).pick(:answer) if id
    @exact_source_id = id if answer
    answer
  end

  def visible_messages
    @conversation.messages.where(private: false).where("content_attributes ->> 'deleted' IS DISTINCT FROM 'true'")
  end

  def unanswered
    messages = visible_messages
    @unanswered ||= messages.incoming.where('id > ?', messages.outgoing.maximum(:id).to_i).reorder(id: :desc).limit(10).pluck(:content)
  end

  def recent_questions
    @recent_questions ||= visible_messages.incoming.reorder(id: :desc).limit(3).pluck(:content)
  end

  def reported_profile
    contact = @conversation.contact
    return {} unless @link && contact && @link.contact_id == contact.id
    return {} unless @link.hmac_verified? || !contact.contact_inboxes.where.not(id: @link.id).exists?

    @reported_profile ||= Captain::ContactContext.new(custom_attributes: contact.custom_attributes).profile.except(
      'balance', 'masked_email', 'latest_order_status', 'pending_orders', 'open_tickets'
    )
  end

  def snapshot
    return {} if @link.nil? || @link.contact_id != @conversation.contact_id

    @snapshot ||= Widget::AccountSnapshot.new(@link).fetch(force: payment?)
  end

  def source
    return 'website' if snapshot.empty?

    snapshot['stale'] ? 'stale server cache' : 'server snapshot'
  end

  def memory
    @memory ||= Captain::Conversation::Memory.new(@conversation).context
  end
end
