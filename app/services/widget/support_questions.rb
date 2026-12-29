# Computed on demand for administrators; no visitor text is copied into Redis.
class Widget::SupportQuestions
  LIMIT = 1000
  HIDDEN = %r{[@＠:/\\<>]|\d{5}|[a-z0-9_-]{20}|密码|密钥|验证码|住址|身份证|手机号|password|secret|token|api.?key}i

  def self.report(account, period)
    scope = account.messages.incoming.where(private: false, created_at: period)
                   .where("messages.content_attributes ->> 'deleted' IS DISTINCT FROM 'true'")
                   .where('char_length(messages.content) BETWEEN 3 AND 100').reorder(id: :desc).limit(LIMIT)
    rows = scope.pluck(:inbox_id, :content, :conversation_id, :id, Arel.sql(<<~SQL.squish))
      NOT EXISTS (
        SELECT 1 FROM messages replies
        WHERE replies.conversation_id = messages.conversation_id AND replies.id > messages.id
          AND replies.message_type = #{Message.message_types.fetch('outgoing')} AND replies.private = FALSE
          AND replies.content_attributes ->> 'deleted' IS DISTINCT FROM 'true'
      )
    SQL
    answers = account.messages.outgoing.joins(:conversation).where(conversation_id: rows.map { |item| item[2] }, private: false,
                                                                  sender_type: 'User', conversations: { status: :resolved })
                     .where("messages.content_attributes ->> 'deleted' IS DISTINCT FROM 'true'")
                     .where('char_length(messages.content) BETWEEN 5 AND 400').reorder(id: :desc).limit(LIMIT)
                     .pluck(:conversation_id, :id, :content).group_by(&:first)
    rows.group_by(&:first).transform_values { |items| summarize(items, answers) }
  end

  def self.summarize(items, answers)
    drafts = {}
    counts = Hash.new { |hash, question| hash[question] = [0, 0] }
    items.each do |_, text, conversation_id, id, unanswered|
      question = text.squish
      next if question.blank? || question.match?(HIDDEN)

      answer = answers[conversation_id]&.reverse_each&.find { |row| row[1] > id }&.last
      drafts[question] ||= answer if answer.present? && !answer.match?(HIDDEN)
      counts[question][0] += 1
      counts[question][1] += 1 if unanswered
    end
    top = counts.sort_by { |_, (total, _)| -total }.first(5)
    open_items = counts.select { |_, (_, pending)| pending.positive? }.sort_by { |_, (_, pending)| -pending }.first(5)
    (top | open_items).map { |question, (total, pending)| { question: question, total: total, unanswered: pending, draft: drafts[question] } }
  end
end
