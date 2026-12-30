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

    notify_clusters(account)
    account.conversations.where(status: [:open, :pending], waiting_since: ..10.minutes.ago)
           .where("additional_attributes ->> 'telegram_topic_id' IS NOT NULL").find_each do |conversation|
      last = conversation.messages.chat.reorder(id: :desc).first
      next unless last&.incoming? && last.created_at <= 10.minutes.ago

      deliver(account, "waiting:#{conversation.id}:#{last.id}", conversation.additional_attributes['telegram_topic_id']) do
        "会话 ##{conversation.display_id} 已超过 10 分钟未回复，请及时处理。"
      end
    end
  end

  def notify_clusters(account)
    categories = { '连接异常' => /无法连接|连不上|用不了|连接超时/, '节点缺失' => /没有节点|没节点|节点为空/,
                   '速度异常' => /速度慢|速度很慢|网速慢|很卡/, '支付异常' => /没到账|未到账|支付失败/ }
    rows = account.messages.incoming.joins(:conversation).where(private: false, created_at: 10.minutes.ago..)
                  .where("messages.content_attributes ->> 'deleted' IS DISTINCT FROM 'true'")
                  .reorder(id: :desc).limit(2000).pluck(:inbox_id, 'conversations.contact_id', :content)
    rows.group_by(&:first).each do |inbox_id, messages|
      categories.each do |label, pattern|
        total = messages.filter_map { |_, id, text| id if text.to_s.match?(pattern) }.uniq.size
        next if total < 5

        deliver(account, "cluster:#{inbox_id}:#{label}:#{Time.current.to_i / 1800}") do
          "疑似集中故障 · 收件箱 ##{inbox_id} · 近 10 分钟有 #{total} 位访客反馈#{label}，请人工核实。"
        end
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
