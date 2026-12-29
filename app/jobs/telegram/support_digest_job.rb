class Telegram::SupportDigestJob < ApplicationJob
  queue_as :scheduled_jobs

  def perform
    Account.where("settings ->> 'telegram_support_digest' = 'true'").find_each do |account|
      next unless account.active? && Telegram::ForumRelayService.configured?(account)

      notify(account)
    rescue StandardError => e
      Rails.logger.warn("Telegram digest account=#{account.id}: #{e.class}")
    end
  end

  private

  def notify(account)
    if Time.current.hour == 9
      deliver(account, "daily:#{Date.yesterday}") do
        rows = Widget::SupportMetrics.dashboard(account, ending: Date.yesterday)
        lines = rows.map do |row|
          counts = row[:counts]
          "#{row[:name]}：新会话 #{counts['new_chats']} · 解决率 #{counts['resolution_rate']} · 转人工 #{counts['handoffs'].to_i}"
        end
        "客服日报 #{Date.yesterday}\n#{lines.join("\n")}".truncate(4000)
      end
    end

    account.conversations.where(status: [:open, :pending], waiting_since: ..10.minutes.ago)
           .where("additional_attributes ->> 'telegram_topic_id' IS NOT NULL").find_each do |conversation|
      last = conversation.messages.chat.reorder(id: :desc).first
      next unless last&.incoming? && last.created_at <= 10.minutes.ago

      deliver(account, "waiting:#{conversation.id}:#{last.id}", conversation.additional_attributes['telegram_topic_id']) do
        "会话 ##{conversation.display_id} 已超过 10 分钟未回复，请及时处理。"
      end
    end
  end

  def deliver(account, event, thread_id = nil)
    key = "support:telegram:#{account.id}:#{event}"
    return unless Redis::Alfred.set(key, 1, nx: true, ex: 2.days.to_i)

    body = { chat_id: Telegram::ForumRelayService.group_id(account), message_thread_id: thread_id, text: yield }.compact
    result = HTTParty.post(Telegram::ForumRelayService.api_url('sendMessage', account), body: body, timeout: 5)
    Redis::Alfred.delete(key) unless result.success? && result.parsed_response['ok']
  rescue StandardError => e
    Redis::Alfred.delete(key)
    Rails.logger.warn("Telegram notification account=#{account.id}: #{e.class}")
  end
end
