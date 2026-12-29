class Captain::Conversation::ReplyPolicy
  TOPICS = { 'plan' => /套餐|订阅/, 'balance' => /余额/, 'expire_time' => /到期|过期/,
             'remaining_traffic' => /流量/, 'account_status' => /账号|账户/ }.freeze
  ESCALATE = /转人工|找客服|人工客服|真人客服|^人工[！!。]?$|退款|扣款异常|重复扣款|支付失败|未到账|没到账|封禁|投诉|还是不行|没有解决|human agent|live agent|talk to an agent|refund|盗号|修改邮箱|重置密码|解绑/i

  def initialize(conversation, trigger = nil)
    @conversation = conversation
    @link = conversation.contact_inbox
    @trigger = trigger
    @text = trigger&.content.to_s.strip
  end

  def escalate?
    return true if @text.match?(ESCALATE)
    return true if @text.present? && recent_questions == [@text] * 3

    unanswered.any? { |question| question.to_s.match?(ESCALATE) }
  end

  def local_reply
    return if @trigger.attachments.present? || unanswered.size > 1
    return '您好，请问有什么可以帮您？' if @text.match?(/\A(?:你好|您好|在吗|在么)[！!？?。]*\z/)
    return exact_faq unless @text.match?(/\A(?:请问|查询|查看)?(?:我|我的)?(?:套餐|余额|剩余流量|到期时间|账户状态)(?:是多少|是什么|还有多少)?[？?。]*\z/)
    return if snapshot['stale']

    key, = TOPICS.find { |_, pattern| pattern.match?(@text) }
    value = snapshot[key]
    return if value.blank?

    label = @text[/套餐|余额|剩余流量|到期时间|账户状态/]
    "#{label}：#{value}。#{diagnosis}"
  end

  def profile
    contact = @conversation.contact
    return {} unless contact && @link && @link.contact_id == contact.id
    return {} unless @link.hmac_verified? || !contact.contact_inboxes.where.not(id: @link.id).exists?

    reported = contact.custom_attributes || {}
    data = snapshot.presence || reported
    { email: contact.email, custom_attributes: data, source: source, previous_topics: previous_topics,
      previous_status: @previous_status, attempted: @attempted, device: reported.slice('device_platform', 'app_version', 'device_name') }
  end

  def summary
    lines = recent_questions.reverse.map do |question|
      question.to_s.gsub(%r{https?://\S+|\S+@\S+|\d{6,}}, '***').squish.truncate(130)
    end
    "转人工 · 最近访客问题（原文摘录）\n#{lines.join("\n")}".truncate(500)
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
    scope.where(id: id).pick(:answer) if id
  end

  def unanswered
    messages = @conversation.messages.where(private: false)
    @unanswered ||= messages.incoming.where('id > ?', messages.outgoing.maximum(:id).to_i).reorder(id: :desc).limit(10).pluck(:content)
  end

  def recent_questions
    @recent_questions ||= @conversation.messages.incoming.where(private: false).reorder(id: :desc).limit(3).pluck(:content)
  end

  def snapshot
    @snapshot ||= Widget::AccountSnapshot.new(@link).fetch
  end

  def source
    return 'website' if snapshot.empty?

    snapshot['stale'] ? 'stale server cache' : 'server snapshot'
  end

  def previous_topics
    return [] unless @link.hmac_verified?

    previous = @link.conversations.where(inbox_id: @conversation.inbox_id, contact_id: @conversation.contact_id)
                    .where('id < ?', @conversation.id).reorder(id: :desc).first
    return [] unless previous

    @previous_status = previous.status
    text = previous.messages.incoming.where(private: false).where("content_attributes ->> 'deleted' IS DISTINCT FROM 'true'")
                   .reorder(id: :desc).limit(3).pluck(:content).join(' ')
    steps = { 'restart' => /已重启|重启过/, 'switch_node' => /已切换节点|换过节点/, 'refresh_subscription' => /已更新订阅|刷新过订阅/ }
    @attempted = steps.select { |_, pattern| text.match?(pattern) }.keys
    TOPICS.select { |_, pattern| pattern.match?(text) }.keys
  end

  def diagnosis
    return '账户已被暂停，请联系人工核实。' if %w[suspended disabled].include?(snapshot['account_status'])
    return '流量已用尽。' if snapshot['traffic_percent'].to_s.match?(/\A100(?:\.0+)?%?\z/)
    return '套餐已到期。' if Date.iso8601(snapshot['expire_time'].to_s) < Date.current
  rescue Date::Error
    nil
  end
end
