class ActionCableListener < BaseListener
  include Events::Types

  def notification_created(event)
    notification, account, unread_count, count = extract_notification_and_account(event)
    tokens = [event.data[:notification].user.pubsub_token]
    broadcast(account, tokens, NOTIFICATION_CREATED, { notification: notification.push_event_data, unread_count: unread_count, count: count })
  end

  def notification_updated(event)
    notification, account, unread_count, count = extract_notification_and_account(event)
    tokens = [event.data[:notification].user.pubsub_token]
    broadcast(account, tokens, NOTIFICATION_UPDATED, { notification: notification.push_event_data, unread_count: unread_count, count: count })
  end

  def notification_deleted(event)
    return if event.data[:notification].user.blank?

    notification, account, unread_count, count = extract_notification_and_account(event)
    tokens = [event.data[:notification].user.pubsub_token]
    broadcast(account, tokens, NOTIFICATION_DELETED, { notification: { id: notification.id }, unread_count: unread_count, count: count })
  end

  def account_cache_invalidated(event)
    account = event.data[:account]
    tokens = user_tokens(account, account.agents)

    broadcast(account, tokens, ACCOUNT_CACHE_INVALIDATED, {
                cache_keys: event.data[:cache_keys]
              })
  end

  def message_created(event)
    message, account = extract_message_and_account(event)
    conversation = message.conversation
    broadcast_conversation_event(conversation, account, MESSAGE_CREATED, message.push_event_data,
                                 contact_tokens(conversation.contact_inbox, message))
  end

  def message_updated(event)
    message, account = extract_message_and_account(event)
    conversation = message.conversation
    broadcast_conversation_event(conversation, account, MESSAGE_UPDATED, message.push_event_data.merge(previous_changes: event.data[:previous_changes]),
                                 contact_tokens(conversation.contact_inbox, message))
  end

  def first_reply_created(event)
    message, account = extract_message_and_account(event)
    conversation = message.conversation
    tokens = user_tokens(account, conversation.inbox.members)

    broadcast(account, tokens, FIRST_REPLY_CREATED, message.push_event_data)
  end

  def conversation_created(event)
    conversation, account = extract_conversation_and_account(event)
    broadcast_conversation_event(conversation, account, CONVERSATION_CREATED, conversation.push_event_data,
                                 contact_inbox_tokens(conversation.contact_inbox))
  end

  def conversation_read(event)
    conversation, account = extract_conversation_and_account(event)
    tokens = user_tokens(account, conversation.inbox.members)

    broadcast(account, tokens, CONVERSATION_READ, conversation.push_event_data)
  end

  def conversation_status_changed(event)
    conversation, account = extract_conversation_and_account(event)
    broadcast_conversation_event(conversation, account, CONVERSATION_STATUS_CHANGED, conversation.push_event_data,
                                 contact_inbox_tokens(conversation.contact_inbox))
  end

  def conversation_updated(event)
    conversation, account = extract_conversation_and_account(event)
    broadcast_conversation_event(conversation, account, CONVERSATION_UPDATED, conversation.push_event_data,
                                 contact_inbox_tokens(conversation.contact_inbox))
  end

  def conversation_typing_on(event)
    conversation = event.data[:conversation]
    account = conversation.account
    user = event.data[:user]
    tokens = typing_event_listener_tokens(account, conversation, user)
    broadcast_widget_typing(event, conversation, user)

    broadcast(
      account,
      tokens,
      CONVERSATION_TYPING_ON,
      conversation: conversation.push_event_data,
      user: user.push_event_data,
      is_private: event.data[:is_private] || false,
      typing_text: event.data[:typing_text]
    )
  end

  def conversation_typing_off(event)
    conversation = event.data[:conversation]
    account = conversation.account
    user = event.data[:user]
    tokens = typing_event_listener_tokens(account, conversation, user)
    broadcast_widget_typing(event, conversation, user)

    broadcast(
      account,
      tokens,
      CONVERSATION_TYPING_OFF,
      conversation: conversation.push_event_data,
      user: user.push_event_data,
      is_private: event.data[:is_private] || false
    )
  end

  def assignee_changed(event)
    conversation, account = extract_conversation_and_account(event)
    tokens = user_tokens(account, conversation.inbox.members)

    broadcast(account, tokens, ASSIGNEE_CHANGED, conversation.push_event_data)
  end

  def team_changed(event)
    conversation, account = extract_conversation_and_account(event)
    tokens = user_tokens(account, conversation.inbox.members)

    broadcast(account, tokens, TEAM_CHANGED, conversation.push_event_data)
  end

  def conversation_contact_changed(event)
    conversation, account = extract_conversation_and_account(event)
    tokens = user_tokens(account, conversation.inbox.members)

    broadcast(account, tokens, CONVERSATION_CONTACT_CHANGED, conversation.push_event_data)
  end

  def contact_created(event)
    contact, account = extract_contact_and_account(event)
    broadcast(account, [account_token(account)], CONTACT_CREATED, contact.push_event_data)
  end

  def contact_updated(event)
    contact, account = extract_contact_and_account(event)
    broadcast(account, [account_token(account)], CONTACT_UPDATED, contact.push_event_data)
  end

  def contact_merged(event)
    contact, account = extract_contact_and_account(event)
    broadcast(account, [account_token(account)], CONTACT_MERGED, contact.push_event_data)
  end

  def contact_deleted(event)
    contact, account = extract_contact_and_account(event)
    broadcast(account, [account_token(account)], CONTACT_DELETED, contact.push_event_data)
  end

  def conversation_mentioned(event)
    conversation, account = extract_conversation_and_account(event)
    user = event.data[:user]

    broadcast(account, [user.pubsub_token], CONVERSATION_MENTIONED, conversation.push_event_data)
  end

  private

  def broadcast_widget_typing(event, conversation, user)
    return unless conversation.inbox.web_widget? && !user.is_a?(Contact) && !event.data[:is_private]

    ::ActionCableBroadcastJob.perform_later(contact_inbox_tokens(conversation.contact_inbox), event.name,
                                           { conversation: { id: conversation.display_id }, account_id: conversation.account_id })
  end

  def broadcast_conversation_event(conversation, account, event, data, contacts)
    staff = user_tokens(account, conversation.inbox.members)
    return broadcast(account, staff + contacts, event, data) unless conversation.inbox.web_widget?

    broadcast(account, staff, event, data)
    return if contacts.empty?

    public_data = if [MESSAGE_CREATED, MESSAGE_UPDATED].include?(event)
                    widget_message(data)
                  else
                    data.slice(:id, :status, :inbox_id, :contact_last_seen_at)
                  end
    ::ActionCableBroadcastJob.perform_later(contacts.uniq, event, public_data.merge(account_id: account.id), widget: true)
  end

  def widget_message(data)
    result = data.slice(:id, :conversation_id, :inbox_id, :created_at, :content, :content_attributes, :content_type,
                        :message_type, :sender_type, :attachments, :source_id, :echo_id, :status, :private)
    changes = data[:previous_changes]&.with_indifferent_access
    if changes&.key?(:content_attributes)
      result[:previous_changes] = { content_attributes: [nil, data[:content_attributes].to_h.slice('submitted_values')] }
    end
    result[:sender] = data[:sender].symbolize_keys.slice(:id, :name, :thumbnail, :type, :avatar_url) if data[:sender]
    result
  end

  def account_token(account)
    "account_#{account.id}"
  end

  def typing_event_listener_tokens(account, conversation, user)
    current_user_token = user.is_a?(Contact) ? conversation.contact_inbox.pubsub_token : user.pubsub_token
    recipients = user_tokens(account, conversation.inbox.members)
    recipients << conversation.contact_inbox.pubsub_token unless conversation.inbox.web_widget?
    recipients - [current_user_token]
  end

  def user_tokens(account, agents)
    agent_tokens = agents.pluck(:pubsub_token)
    admin_tokens = account.administrators.pluck(:pubsub_token)
    (agent_tokens + admin_tokens).uniq
  end

  def contact_tokens(contact_inbox, message)
    return [] if message.private?
    return [] if message.activity?
    return [] if contact_inbox.nil?

    contact_inbox_tokens(contact_inbox)
  end

  def contact_inbox_tokens(contact_inbox)
    contact = contact_inbox.contact

    return [contact_inbox.pubsub_token] unless contact_inbox.hmac_verified?

    contact.contact_inboxes.where(inbox_id: contact_inbox.inbox_id, hmac_verified: true).pluck(:pubsub_token).compact
  end

  def broadcast(account, tokens, event_name, data)
    return if tokens.blank?

    payload = data.merge(account_id: account.id)
    # So the frondend knows who performed the action.
    # Useful in cases like conversation assignment for generating a notification with assigner name.
    payload[:performer] = Current.user&.push_event_data if Current.user.present?

    ::ActionCableBroadcastJob.perform_later(tokens.uniq, event_name, payload)
  end
end

ActionCableListener.prepend_mod_with('ActionCableListener')
