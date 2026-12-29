module Enterprise::MessageTemplates::HookExecutionService
  MAX_ATTACHMENT_WAIT_SECONDS = 4

  def trigger_templates
    super
    return unless should_process_captain_response?
    return perform_handoff unless inbox.captain_active?

    schedule_captain_response
  end

  private

  def schedule_captain_response
    wait = (1 + message.attachments.size.clamp(1, MAX_ATTACHMENT_WAIT_SECONDS)).seconds
    Captain::Conversation::ResponseBuilderJob.set(wait: wait).perform_later(conversation, inbox.captain_assistant, message.id)
  end

  def should_process_captain_response?
    conversation.pending? && !message.private? && message.incoming? && inbox.captain_assistant.present?
  end

  def perform_handoff
    return unless conversation.pending?

    Rails.logger.info("Captain limit exceeded, performing handoff mid-conversation for conversation: #{conversation.id}")
    conversation.messages.create!(
      message_type: :outgoing,
      account_id: conversation.account.id,
      inbox_id: conversation.inbox.id,
      content: 'Transferring to another agent for further assistance.'
    )
    conversation.bot_handoff!
  end
end
