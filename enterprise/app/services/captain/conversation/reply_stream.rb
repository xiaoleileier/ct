# Ephemeral, widget-only. Never store a partial response as a Message.
class Captain::Conversation::ReplyStream
  PRIVATE_TEXT = %r{<|(?:reasoning|analysis|thought_process|思考过程|内部推理)\s*["']?\s*[:：]|conversation_handoff}i
  PREFIX = /\A\s*\{\s*"response"\s*:\s*"((?:[^"\\]|\\.)*)/m

  def initialize(conversation, trigger)
    @conversation = conversation
    @trigger = trigger
    @token = conversation.contact_inbox.pubsub_token if conversation.inbox.web_widget?
    @last_check = 0
    reset
  end

  def reset
    @last_preview = 0
    @buffer = +''
    finish
  end

  def append(fragment)
    now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    if now - @last_check >= 0.25
      @last_check = now
      throw :captain_cancelled unless active?
    end
    return unless fragment.is_a?(String)

    @buffer << fragment
    throw :captain_invalid if @buffer.bytesize > 65_536
    return unless @token && now - @last_preview >= 0.12

    @last_preview = now
    # Decode only the first top-level response string, never raw tokens or tool calls.
    value = PREFIX.match(@buffer)&.[](1)
    return unless value

    preview = JSON.parse(%("#{value}"))
    return finish if preview.length > 10_000 || preview.match?(PRIVATE_TEXT) || preview.lstrip.start_with?('{', '[', '```')
    return if preview.strip.empty? || 'conversation_handoff'.start_with?(preview.strip.downcase)

    return finish if Current.captain_evidence && !Current.captain_evidence.supported?(preview)

    broadcast(preview)
  rescue JSON::ParserError
    # An escape or surrogate pair may straddle two chunks.
    nil
  end

  def finish
    broadcast(nil) if @token && @visible
  end

  private

  def active?
    @conversation.class.uncached do
      recent = @conversation.messages.where(private: false, message_type: [:incoming, :outgoing])
                            .where("content_attributes ->> 'deleted' IS DISTINCT FROM 'true'").where('id > ?', @trigger.id)
      scope = @conversation.class.pending.where(id: @conversation.id, contact_id: @conversation.contact_id,
                                                 contact_inbox_id: @conversation.contact_inbox_id)
      scope.where.not(id: recent.select(:conversation_id)).exists? && Redis::Alfred.get("support:typing:#{@conversation.id}").blank?
    end
  end

  def broadcast(text)
    @visible = text.present?
    payload = { id: @conversation.display_id, trigger: @trigger.id, text: text }
    ActionCable.server.broadcast(@token, { event: 'captain.preview', data: payload })
  rescue StandardError => e
    Rails.logger.warn("Captain preview unavailable: #{e.class}")
  end
end
