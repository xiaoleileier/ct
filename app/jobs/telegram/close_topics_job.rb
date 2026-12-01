# frozen_string_literal: true

class Telegram::CloseTopicsJob < ApplicationJob
  queue_as :low

  def perform(account_id, topic_ids)
    account = Account.find_by(id: account_id)
    return unless account && Telegram::ForumRelayService.configured?(account)

    gid = Telegram::ForumRelayService.group_id(account)
    url = Telegram::ForumRelayService.api_url('closeForumTopic', account)

    Array(topic_ids).uniq.each do |topic_id|
      next if topic_id.blank?

      HTTParty.post(url, body: {
        chat_id: gid,
        message_thread_id: topic_id
      })
    rescue StandardError => e
      Rails.logger.warn "Telegram close topic #{topic_id} failed: #{e.message}"
    end
  end
end
