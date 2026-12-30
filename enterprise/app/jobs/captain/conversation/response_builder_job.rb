require 'timeout'

class Captain::Conversation::ResponseBuilderJob < MutexApplicationJob
  MAX_MESSAGE_LENGTH = 10_000
  retry_on ActiveStorage::FileNotFoundError, attempts: 3, wait: 2.seconds
  retry_on Faraday::BadRequestError, attempts: 3, wait: 2.seconds

  def perform(conversation, assistant, message_id = nil)
    @conversation = conversation
    @assistant = assistant

    Current.executed_by = @assistant

    @trigger = public_chat.reorder(id: :desc).first
    return unless @trigger&.incoming? && (!message_id || message_id == @trigger.id)
    return unless eligible?

    return defer_reply if typing?

    with_lock("captain:reply:#{conversation.id}:#{@trigger.id}", 180) { generate_and_process_response }
  rescue MutexApplicationJob::LockAcquisitionError
    nil
  rescue StandardError => e
    raise e if e.is_a?(ActiveStorage::FileNotFoundError) || e.is_a?(Faraday::BadRequestError)

    handle_error(e)
  ensure
    Current.captain_usage = nil
    Current.captain_evidence = nil
    Current.executed_by = nil
  end

  private

  delegate :account, :inbox, to: :@conversation

  def public_chat
    @conversation.messages.where(private: false, message_type: [:incoming, :outgoing])
                 .where("content_attributes ->> 'deleted' IS DISTINCT FROM 'true'")
  end

  def eligible?
    @conversation.pending? && @conversation.inbox.captain_assistant == @assistant &&
      public_chat.reorder(id: :desc).pick(:id) == @trigger.id
  end

  def typing?
    Redis::Alfred.get("support:typing:#{@conversation.id}").present?
  end

  def defer_reply
    self.class.set(wait: 9.seconds).perform_later(@conversation, @assistant, @trigger.id)
  end

  def publish
    event = @conversation.with_lock do
      next unless eligible?

      if typing?
        defer_reply
        next
      end
      yield
    end
    Widget::SupportMetrics.record(inbox.id, event) if event
    return unless event == 'replies'

    Widget::SupportMetrics.record(inbox.id, 'latency_ms', ((Time.current - @trigger.created_at) * 1000).round)
    Widget::SupportMetrics.record(inbox.id, 'measured_replies')
  end

  def generate_and_process_response
    @conversation.reload
    return unless eligible?

    @conversation.reload_contact
    @policy = Captain::Conversation::ReplyPolicy.new(@conversation, @trigger)
    if @policy.escalate?
      @policy.order_status if @policy.payment?
      return publish { handoff }
    end

    local = @policy.local_reply
    unless local
      return publish { handoff } unless Widget::SupportMetrics.allow_model?(@conversation)

      Current.captain_usage = { inbox: inbox.id, visitor: @conversation.contact_id }
    end
    @response = local ? { 'response' => local } : guarded_reply
    return if @cancelled

    publish do
      next handoff if handoff_requested?

      create_messages
      account.increment_response_usage unless local
      local ? 'local_replies' : 'replies'
    end
  ensure
    @stream&.finish
  end

  def guarded_reply
    @stream = Captain::Conversation::ReplyStream.new(@conversation, @trigger) if inbox.web_widget? && ENV['CAPTAIN_STREAM'] != 'false'
    @profile = @policy.profile
    Current.captain_evidence = Captain::Conversation::ReplyEvidence.new(@trigger.content.to_s, @profile)
    catch(:captain_cancelled) do
      return catch(:captain_invalid) do
        seconds = ENV.fetch('CAPTAIN_REPLY_TIMEOUT', '45').to_i.clamp(5, 120)
        Current.captain_usage[:deadline] = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
        Timeout.timeout(seconds) { model_reply }
      end
    end
    Widget::SupportMetrics.record(inbox.id, 'ai_cancelled') if Current.captain_usage&.dig(:in_attempt)
    @cancelled = true
    @conversation.reload
    defer_reply if eligible?
    nil
  rescue Timeout::Error
    Widget::SupportMetrics.record(inbox.id, 'ai_timeout')
    nil
  end

  def model_reply
    history = collect_previous_messages
    image = history.reverse.take_while { |message| message[:role] == 'user' }.any? do |message|
      message[:content].is_a?(Array) && message[:content].any? { |part| part[:type] == 'image_url' }
    end
    if captain_v2_enabled? && !image
      callbacks = @stream ? { reply_stream: @stream } : {}
      runner = Captain::Assistant::AgentRunnerService.new(assistant: @assistant, conversation: @conversation, callbacks: callbacks)
      runner.generate_response(message_history: history, customer_profile: @profile)
    else
      Captain::Llm::AssistantChatService.new(assistant: @assistant).generate_response(
        message_history: history, contact: @profile, inbox_id: inbox.id, stream: @stream
      )
    end
  end

  def collect_previous_messages
    messages = public_chat.where('id <= ?', @trigger.id).includes(:attachments).reorder(id: :desc).limit(24)
    @previous_reply_id = public_chat.outgoing.maximum(:id).to_i
    messages.reverse.map do |message|
      message_hash = {
        content: prepare_multimodal_message_content(message),
        role: determine_role(message)
      }

      # Include agent_name if present in additional_attributes
      message_hash[:agent_name] = message.additional_attributes['agent_name'] if message.additional_attributes&.dig('agent_name').present?

      message_hash
    end
  end

  def determine_role(message)
    message.message_type == 'incoming' ? 'user' : 'assistant'
  end

  def prepare_multimodal_message_content(message)
    if message.id <= @previous_reply_id
      return Captain::Redaction.clean(message.content).truncate(1500).presence || '[Attachment]'
    end

    Captain::OpenAiMessageBuilderService.new(message: message).generate_content
  end

  def handoff_requested?
    return true if @response.blank?

    value = @response['response'] || @response[:response] || @response['content'] || @response[:content]
    return true unless value.is_a?(String)

    text = value.strip
    return true if Current.captain_evidence && !Current.captain_evidence.supported?(text)
    return true if text.match?(Captain::Conversation::ReplyStream::PRIVATE_TEXT)
    return true if text.match?(/\A(?:```(?:json)?\s*)?[\[{]|["']reasoning["']\s*:/i)

    text.blank? || text.match?(/conversation_handoff|转接人工|转人工|为您转接|转给人工|排队等待中|转交人工|切换人工|接入人工|无法确认答案|无法回答/i) ||
      public_chat.outgoing.where(sender: @assistant).reorder(id: :desc).limit(2).pluck(:content).then do |answers|
        answers.size == 2 && answers.all? { |answer| Captain::Conversation::Memory.similar?(text, answer) }
      end
  end

  def handoff
    I18n.with_locale(account.locale) do
      text = @assistant.config['handoff_message'].presence || I18n.t('conversations.captain.handoff')
      text = "最近订单状态：#{@policy.order_status}。这不代表本次款项已到账。#{text}" if @policy.order_status
      create_outgoing_message(text, handoff: true)
      @conversation.messages.create!(message_type: :outgoing, private: true, account: account, inbox: inbox,
                                     sender: @assistant, content: @policy.summary)
      @conversation.bot_handoff!
    end
    'handoffs'
  end

  def create_messages
    content = @response['response'] || @response[:response] || @response['content'] || @response[:content]

    agent_name = @response['agent_name'] || @response[:agent_name]
    validate_message_content!(content)
    content = content.to_s.truncate(MAX_MESSAGE_LENGTH)
    create_outgoing_message(content, agent_name: agent_name)
  end

  def validate_message_content!(content)
    raise ArgumentError, 'Message content cannot be blank' if content.blank?
  end

  def create_outgoing_message(message_content, agent_name: nil, handoff: false)
    additional_attrs = {}
    source_id = @policy.exact_source_id || Current.captain_evidence&.exact_source(message_content)
    additional_attrs[:captain_faq_id] = source_id if source_id && !handoff
    additional_attrs[:agent_name] = agent_name if agent_name.present?

    @conversation.messages.create!(
      message_type: :outgoing,
      account_id: account.id,
      inbox_id: inbox.id,
      sender: @assistant,
      content: message_content,
      content_attributes: handoff ? { captain_handoff: true, captain_gap: @response.present? } : { captain_answer: true },
      additional_attributes: additional_attrs
    )
  end

  def handle_error(error)
    log_error(error)
    publish { handoff } if @policy
    true
  end

  def log_error(error)
    ChatwootExceptionTracker.new(error, account: account).capture_exception
  end

  def captain_v2_enabled?
    account.feature_enabled?('captain_integration_v2')
  end
end
