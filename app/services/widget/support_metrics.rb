class Widget::SupportMetrics
  EVENTS = %w[replies local_replies handoffs lookup_ok lookup_failed loaded timeout disconnected reconnected api_timeout tokens
              sdk_load_failed ai_cancelled ai_requests ai_success ai_fallback ai_limited ai_timeout latency_ms measured_replies priced_tokens cost_micros].freeze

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

  def self.allow_model?(chat)
    limit = ENV.fetch('CAPTAIN_VISITOR_PER_MINUTE', '8').to_i.clamp(1, 1000)
    bucket = "captain:limit:#{chat.account_id}:#{chat.inbox_id}:#{chat.contact_id}"
    script = "local n=redis.call('incr',KEYS[1]); if n==1 then redis.call('expire',KEYS[1],60) end; return n"
    n = $alfred.with { |redis| redis.eval(script, keys: [bucket]) }
    return true if n <= limit

    record(chat.inbox_id, 'ai_limited')
    false
  rescue StandardError => e
    Rails.logger.warn("Captain limiter unavailable: #{e.class}")
    false
  end

  def self.visitor_event(event, amount = 1)
    context = Current.captain_usage
    return unless context

    inbox = context[:inbox]
    record(inbox, event, amount)
    return unless %w[tokens ai_requests].include?(event)

    name = "#{key(inbox)}:#{event}"
    $alfred.with do |redis|
      redis.multi do |tx|
        tx.zincrby(name, amount, context[:visitor].to_s)
        tx.expire(name, 31.days.to_i)
      end
    end
  rescue StandardError => e
    Rails.logger.warn("Captain visitor metrics unavailable: #{e.class}")
  end

  def self.visitors(inbox, dates)
    prefix = "support:report:#{SecureRandom.hex(12)}"
    calls = "#{prefix}:calls"
    tokens = "#{prefix}:tokens"
    $alfred.with do |redis|
      redis.multi do |tx|
        tx.zunionstore(calls, dates.map { |date| "#{key(inbox, date)}:ai_requests" })
        tx.expire(calls, 60)
        tx.zunionstore(tokens, dates.map { |date| "#{key(inbox, date)}:tokens" })
        tx.expire(tokens, 60)
      end
      top = redis.zrevrange(calls, 0, 9, with_scores: true)
      totals = redis.pipelined { |tx| top.each { |id, _| tx.zscore(tokens, id) } }
      count = redis.zcard(calls)
      redis.del(calls, tokens)
      [count, top.each_with_index.map { |(id, n), i| { id: id, calls: n.to_i, tokens: totals[i]&.to_i || '—' } }]
    end
  end

  def self.usage(inbox_id, model, input, output, total)
    if Current.captain_usage&.dig(:inbox) == inbox_id
      visitor_event('tokens', total.to_i)
    else
      record(inbox_id, 'tokens', total.to_i)
    end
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
    feedback = account.messages.outgoing.reorder(nil).where(private: false, created_at: period, sender_type: 'Captain::Assistant')
                      .where("content_attributes ->> 'deleted' IS DISTINCT FROM 'true'")
                      .where("content_attributes ->> 'captain_feedback' IN ('yes','no')")
    votes = feedback.group(:inbox_id, Arel.sql("content_attributes ->> 'captain_feedback'")).count
    outcomes = questions ? faq_outcomes(feedback) : {}
    samples = questions ? Widget::SupportQuestions.report(account, period) : {}
    inboxes = account.inboxes.select(:id, :name)
    inboxes = inboxes.preload(:captain_assistant) if questions && Inbox.reflect_on_association(:captain_assistant)
    inboxes.map do |inbox|
      _, total, resolved, seconds, contacts = rows.fetch(inbox.id, [nil, 0, 0, nil, 0])
      history = daily(inbox.id, dates)
      counts = history.compact.reduce({}) { |sum, day| sum.merge(day) { |_, a, b| a + b } }
      counts['ai_solved'] = votes.fetch([inbox.id, 'yes'], 0)
      counts['ai_unsolved'] = votes.fetch([inbox.id, 'no'], 0)
      counts['ai_rating'] = rate(counts['ai_solved'], counts['ai_solved'] + counts['ai_unsolved'])
      counts['new_chats'] = total
      counts['csat'] = ratings[inbox.id]&.round(2)&.to_f || '—'
      counts['captain_only'] = automated.fetch(inbox.id, '—')
      counts['first_reply'] = seconds&.round(1) || '—'
      counts['resolution_rate'] = rate(resolved, total)
      counts['repeat_rate'] = rate(total - contacts, total)
      enrich(counts)
      counts['ai_visitors'], top = visitors(inbox.id, dates)
      row = { visitors: top, name: inbox.name, counts: counts, trend: dates.zip(history) }
      if questions
        row.merge!(questions: samples.fetch(inbox.id, []), assistant_id: inbox.try(:captain_assistant)&.id,
                   faq_outcomes: outcomes.fetch(inbox.id, []))
      end
      row
    end
  end

  # Attribute only verbatim answers, never the entire set of retrieved candidates.
  def self.faq_outcomes(feedback)
    votes = feedback.where("additional_attributes ->> 'captain_faq_id' IS NOT NULL")
                   .group(:inbox_id, Arel.sql("additional_attributes ->> 'captain_faq_id'"))
                   .pluck(:inbox_id, Arel.sql("additional_attributes ->> 'captain_faq_id'"),
                          Arel.sql("COUNT(*) FILTER (WHERE content_attributes ->> 'captain_feedback' = 'yes')"), Arel.sql('COUNT(*)'))
    votes.group_by(&:first).transform_values do |items|
      items.sort_by(&:last).reverse.first(10).map do |_, id, solved, total|
        { id: id, solved: solved, total: total, rate: rate(solved, total) }
      end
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
    completed = counts['ai_requests'].to_i - counts['ai_cancelled'].to_i
    counts['ai_success_rate'] = completed.positive? ? rate(counts['ai_success'].to_i, completed) : '—'
    counts['load_rate'] = rate(counts['loaded'].to_i, counts.values_at('loaded', 'timeout', 'sdk_load_failed').compact.sum)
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
