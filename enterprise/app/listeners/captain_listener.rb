class CaptainListener < BaseListener
  include ::Events::Types

  def conversation_resolved(event)
    conversation = extract_conversation_and_account(event)[0]
    assistant = conversation.inbox.captain_assistant

    return unless conversation.inbox.captain_active?

    Captain::Llm::ContactNotesService.new(assistant, conversation).generate_and_update_notes if assistant.config['feature_memory'].present?
    return unless ActiveModel::Type::Boolean.new.cast(assistant.config['feature_faq'])

    Captain::Llm::ConversationFaqService.new(assistant, conversation).generate_and_deduplicate
  end
end
