class Widget::SupportMetrics
  EVENTS = %w[replies local_replies handoffs lookup_ok lookup_failed loaded timeout disconnected reconnected api_timeout tokens
              latency_ms measured_replies priced_tokens cost_micros].freeze

  def self.record(inbox_id, event, count = 1)
    return unless EVENTS.include?(event)

    $alfred.with do |redis|
      name = key(inbox_id)
      redis.multi do |tx|
        tx.hincrby(name, event, count)
        tx.expire(name, 31.days.to_i)
      end
    end
  rescue StandardError => e
    Rails.logger.warn("Support metrics unavailable: #{e.class}")
  end

  def self.usage(inbox_id, model, input, output, total)
    record(inbox_id, 'tokens', total.to_i)
    prices = JSON.parse(ENV.fetch('CAPTAIN_COST_PER_MILLION', '{}'))[model.to_s]
    return unless prices && input && output && total.to_i == input.to_i + output.to_i

    micros = Float(prices.fetch('input')) * input.to_i + Float(prices.fetch('output')) * output.to_i
    record(inbox_id, 'cost_micros', micros.round)
    record(inbox_id, 'priced_tokens', total.to_i)
  rescue StandardError => e
    Rails.logger.warn("Captain pricing unavailable: #{e.class}")
  end

  def self.dashboard(account, days: 1, ending: Date.current, questions: false)
    dates = ((ending - days + 1)..ending).to_a
    period = dates.first.beginning_of_day..ending.end_of_day
    rows = account.conversations.where(created_at: period).group(:inbox_id).pluck(
      :inbox_id, Arel.sql('COUNT(*)'), Arel.sql("COUNT(*) FILTER (WHERE status = #{Conversation.statuses.fetch('resolved')})"),
      Arel.sql('AVG(EXTRACT(EPOCH FROM (first_reply_created_at - created_at)))'), Arel.sql('COUNT(DISTINCT contact_id)')
    ).index_by(&:first)
    ratings = account.csat_survey_responses.joins(:conversation).where(created_at: period).group('conversations.inbox_id').average(:rating)
    automated = automation(account, period)
    samples = questions ? Widget::SupportQuestions.report(account, period) : {}
    inboxes = account.inboxes.select(:id, :name)
    inboxes = inboxes.preload(:captain_assistant) if questions && Inbox.reflect_on_association(:captain_assistant)
    inboxes.map do |inbox|
      _, total, resolved, seconds, contacts = rows.fetch(inbox.id, [nil, 0, 0, nil, 0])
      history = daily(inbox.id, dates)
      counts = history.compact.reduce({}) { |sum, day| sum.merge(day) { |_, a, b| a + b } }
      counts['new_chats'] = total
      counts['csat'] = ratings[inbox.id]&.round(2)&.to_f || '—'
      counts['captain_only'] = automated.fetch(inbox.id, '—')
      counts['first_reply'] = seconds&.round(1) || '—'
      counts['resolution_rate'] = rate(resolved, total)
      counts['repeat_rate'] = rate(total - contacts, total)
      enrich(counts)
      row = { name: inbox.name, counts: counts, trend: dates.zip(history) }
      row.merge!(questions: samples.fetch(inbox.id, []), assistant_id: inbox.try(:captain_assistant)&.id) if questions
      row
    end
  end

  def self.automation(account, period)
    chats = account.conversations.where(created_at: period)
    replies = account.messages.outgoing.reorder(nil).where(private: false, conversation_id: chats.select(:id))
                     .where("content_attributes ->> 'deleted' IS DISTINCT FROM 'true'")
    assisted = replies.where(sender_type: 'Captain::Assistant').select(:conversation_id)
    human = replies.where(sender_type: 'User').select(:conversation_id)
    total = chats.where(id: assisted).group(:inbox_id).count
    solo = chats.resolved.where(id: assisted).where.not(id: human).group(:inbox_id).count
    total.to_h { |id, n| [id, rate(solo.fetch(id, 0), n)] }
  end

  def self.enrich(counts)
    measured = counts['measured_replies'].to_i
    counts['ai_seconds'] = measured.positive? ? (counts['latency_ms'].to_i / 1000.0 / measured).round(2) : '—'
    priced = counts['priced_tokens'].to_i
    counts['cost'] = priced.positive? && priced == counts['tokens'] ? (counts['cost_micros'].to_i / 1e6).round(5) : '—'
    counts['handoff_rate'] = rate(counts['handoffs'].to_i, counts.values_at('replies', 'local_replies', 'handoffs').compact.sum)
    counts['lookup_rate'] = rate(counts['lookup_ok'].to_i, counts.values_at('lookup_ok', 'lookup_failed').compact.sum)
    counts['load_rate'] = rate(counts['loaded'].to_i, counts.values_at('loaded', 'timeout').compact.sum)
  end

  def self.rate(part, total)
    total.zero? ? '—' : "#{(100.0 * part / total).round(1)}%"
  end

  def self.daily(inbox_id, dates)
    results = $alfred.with { |redis| redis.pipelined { |tx| dates.each { |date| tx.hgetall(key(inbox_id, date)) } } }
    results.map { |row| row.presence&.transform_values(&:to_i) }
  end

  def self.key(inbox_id, date = Date.current)
    "support:#{inbox_id}:#{date.iso8601}"
  end
end
