class Telegram::RefreshProfileJob < ApplicationJob
  queue_as :default

  def perform(id)
    chat = Conversation.find_by(id: id)
    return unless chat && Telegram::ForumRelayService.configured?(chat.account)

    Telegram::ForumRelayService.new(conversation: chat).edit_card
  end
end
