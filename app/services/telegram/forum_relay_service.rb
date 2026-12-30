# frozen_string_literal: true

class Telegram::ForumRelayService
  def initialize(message: nil, conversation: nil)
    @message = message
    @conversation = conversation || message&.conversation
  end

  attr_reader :message, :conversation

  def self.configured?(account = nil)
    bot_token(account).present? && group_id(account).present? && enabled?(account)
  end

  def self.enabled?(account = nil)
    return true if account.blank? || account.settings.blank? || !account.settings.key?('telegram_relay_enabled')

    ActiveModel::Type::Boolean.new.cast(account.settings['telegram_relay_enabled'])
  end

  def self.bot_token(account)
    account&.settings&.dig('telegram_relay_bot_token').presence
  end

  def self.group_id(account)
    account&.settings&.dig('telegram_relay_group_id').presence
  end

  def self.api_url(endpoint, account = nil)
    "https://api.telegram.org/bot#{bot_token(account)}/#{endpoint}"
  end

  def perform
    return unless self.class.configured?(account)
    return if message.source_id&.start_with?('telegram_')
    return if message.private?
    return if message.activity?
    return if message.input_csat?

    topic_id = ensure_topic_id!
    return if topic_id.blank?

    relay_message(topic_id)
  end

  def self.handle_conversation_status_change(conversation)
    account = conversation.account
    return unless configured?(account)

    topic_id = conversation.additional_attributes['telegram_topic_id']
    return if topic_id.blank?

    gid = group_id(account)

    if conversation.resolved?
      HTTParty.post(api_url('closeForumTopic', account), body: {
        chat_id: gid,
        message_thread_id: topic_id
      }, timeout: 5)
    elsif conversation.open? || conversation.pending?
      HTTParty.post(api_url('reopenForumTopic', account), body: {
        chat_id: gid,
        message_thread_id: topic_id
      }, timeout: 5)
    end
  rescue StandardError => e
    Rails.logger.warn "Telegram Forum Relay status change failed: #{e.class}"
  end

  def self.update_topic_title(conversation)
    account = conversation.account
    return unless configured?(account)

    topic_id = conversation.additional_attributes['telegram_topic_id']
    return if topic_id.blank?

    name = build_topic_name(conversation)
    HTTParty.post(api_url('editForumTopic', account), body: {
      chat_id: group_id(account),
      message_thread_id: topic_id,
      name: name
    })
  rescue StandardError => e
    Rails.logger.warn "Telegram Forum Relay update title failed: #{e.class}"
  end

  def self.build_topic_name(conv)
    c = conv.contact
    name_part = c.name.presence || '访客'
    phone_part = c.phone_number.present? ? " 📱#{c.phone_number}" : ''
    "💬 ##{conv.display_id} - #{name_part}#{phone_part}".truncate(120)
  end

  def self.delete_telegram_message(message)
    account = message.account
    return unless configured?(account)

    gid = group_id(account)
    tg_msg_id = message.additional_attributes&.[]('telegram_message_id') ||
                (message.source_id.to_s.start_with?('telegram_') ? message.source_id.sub(/^telegram_/, '') : nil)
    return if tg_msg_id.blank?

    HTTParty.post(api_url('deleteMessage', account), body: {
      chat_id: gid,
      message_id: tg_msg_id
    })
  rescue StandardError => e
    Rails.logger.warn "Failed to delete message on Telegram: #{e.class}"
  end

  private

  delegate :contact, :account, :inbox, to: :conversation

  def ensure_topic_id!
    conversation.reload
    existing_id = conversation.additional_attributes&.[]('telegram_topic_id')
    return existing_id if existing_id.present?

    newly_created = false
    topic_id = conversation.with_lock do
      conversation.reload
      current_id = conversation.additional_attributes&.[]('telegram_topic_id')
      if current_id.present?
        current_id
      else
        created_id = create_topic_on_telegram!
        if created_id.present?
          newly_created = true
          attrs = (conversation.additional_attributes || {}).merge('telegram_topic_id' => created_id)
          conversation.update_column(:additional_attributes, attrs)
        end
        created_id
      end
    end

    send_initial_profile_card(topic_id) if newly_created && topic_id.present?

    topic_id
  end

  def create_topic_on_telegram!
    topic_name = self.class.build_topic_name(conversation)
    response = HTTParty.post(self.class.api_url('createForumTopic', account), body: {
      chat_id: self.class.group_id(account),
      name: topic_name
    })

    if response.success? && response.parsed_response['ok']
      response.parsed_response.dig('result', 'message_thread_id')
    else
      Rails.logger.error "Failed to create Telegram forum topic: #{response.body}"
      nil
    end
  end

  def build_profile_card_text(_conv_url = nil, force: false)
    conversation.reload
    snapshot = Widget::AccountSnapshot.new(conversation.contact_inbox).fetch(force: force)
    Telegram::ProfileCard.new(conversation, snapshot).text
  end

  def build_profile_card_buttons(conv_url = nil)
    frontend_url = ENV['FRONTEND_URL'].presence || 'http://localhost:3000'
    url = conv_url || "#{frontend_url}/app/accounts/#{account.id}/conversations/#{conversation.display_id}"
    Telegram::ProfileMenu.new(conversation).main(url)
  end

  def edit_card(buttons: nil, force: false, preview: nil)
    card = conversation.additional_attributes['telegram_card_message_id']
    return false unless card && self.class.configured?(account)

    body = { chat_id: self.class.group_id(account), message_id: card }
    if buttons && !preview
      endpoint = 'editMessageReplyMarkup'
    else
      endpoint = 'editMessageText'
      text = build_profile_card_text(force: force)
      return false if card != conversation.additional_attributes['telegram_card_message_id']

      text = "#{text}\n\n<b>待发送内容</b>\n#{CGI.escapeHTML(preview)}" if preview
      body.merge!(text: text, parse_mode: 'HTML', disable_web_page_preview: true)
    end
    body[:reply_markup] = (buttons || build_profile_card_buttons).to_json
    result = HTTParty.post(self.class.api_url(endpoint, account), body: body, timeout: 5).parsed_response
    result['ok'] || result['description'].to_s.include?('message is not modified')
  rescue StandardError => e
    Rails.logger.warn "Telegram card refresh failed: #{e.class}"
    false
  end

  def send_initial_profile_card(topic_id)
    card_text = build_profile_card_text
    buttons = build_profile_card_buttons

    res = HTTParty.post(self.class.api_url('sendMessage', account), body: {
      chat_id: self.class.group_id(account),
      message_thread_id: topic_id,
      text: card_text,
      parse_mode: 'HTML',
      disable_web_page_preview: true,
      reply_markup: buttons.to_json
    }, timeout: 5)

    if res.success? && res.parsed_response['ok']
      card_msg_id = res.parsed_response.dig('result', 'message_id')
      attrs = (conversation.additional_attributes || {}).merge('telegram_card_message_id' => card_msg_id)
      conversation.update_column(:additional_attributes, attrs)
    end
  end

  public :edit_card, :build_profile_card_text, :build_profile_card_buttons, :send_initial_profile_card

  def relay_message(topic_id)
    sender_prefix = if message.incoming?
                      "💬 <b>客户</b>:\n"
                    elsif message.sender_type == 'Captain::Assistant'
                      "🤖 <b>Captain AI</b>:\n"
                    else
                      sender_name = message.sender&.name.presence || '客服'
                      "🧑‍💼 <b>#{CGI.escapeHTML(sender_name)} [后台]</b>:\n"
                    end

    if message.content.present?
      text = "#{sender_prefix}#{CGI.escapeHTML(message.content)}".truncate(4000, omission: '... (消息过长已截断)')
      res = HTTParty.post(self.class.api_url('sendMessage', account), body: {
        chat_id: self.class.group_id(account),
        message_thread_id: topic_id,
        text: text,
        parse_mode: 'HTML'
      })

      if res.success? && res.parsed_response['ok']
        tg_id = res.parsed_response.dig('result', 'message_id')
        attrs = (message.additional_attributes || {}).merge('telegram_message_id' => tg_id)
        message.update_column(:additional_attributes, attrs)
      end

      # Auto-heal: If topic was deleted or closed in Telegram, recreate and re-send
      if res.parsed_response.is_a?(Hash) && res.parsed_response['error_code'] == 400 &&
         res.parsed_response['description']&.include?('message thread not found')
        Rails.logger.warn "Telegram topic #{topic_id} not found, recreating forum topic..."
        new_topic_id = conversation.with_lock do
          conversation.reload
          current_id = conversation.additional_attributes&.[]('telegram_topic_id')
          if current_id.present? && current_id != topic_id
            current_id
          else
            created_id = create_topic_on_telegram!
            if created_id.present?
              attrs = (conversation.additional_attributes || {}).merge('telegram_topic_id' => created_id)
              conversation.update_column(:additional_attributes, attrs)
              send_initial_profile_card(created_id)
            end
            created_id
          end
        end

        if new_topic_id.present?
          HTTParty.post(self.class.api_url('sendMessage', account), body: {
            chat_id: self.class.group_id(account),
            message_thread_id: new_topic_id,
            text: text,
            parse_mode: 'HTML'
          })
          topic_id = new_topic_id
        end
      end
    end

    relay_attachments(topic_id) if message.attachments.present?
  end

  def relay_attachments(topic_id)
    message.attachments.each do |att|
      if animation?(att)
        send_telegram_file('sendAnimation', :animation, att, topic_id)
      elsif att.image?
        send_telegram_file('sendPhoto', :photo, att, topic_id)
      elsif att.audio?
        send_telegram_file('sendAudio', :audio, att, topic_id)
      elsif att.video?
        send_telegram_file('sendVideo', :video, att, topic_id)
      else
        send_telegram_file('sendDocument', :document, att, topic_id)
      end
    end
  end

  def animation?(att)
    content_type = (att.file.attached? ? att.file.content_type : '').to_s.downcase
    filename = (att.file.attached? ? att.file.filename.to_s : att.fallback_title.to_s).downcase
    url = att.download_url.to_s.downcase
    content_type == 'image/gif' ||
      filename.end_with?('.gif') ||
      filename.include?('animation') ||
      url.end_with?('.gif') ||
      url.include?('animation')
  end

  def send_telegram_file(action, field, att, topic_id)
    gid = self.class.group_id(account)
    url = self.class.api_url(action, account)

    res = if att.file.attached?
            att.file.open do |tempfile|
              HTTParty.post(url, body: {
                chat_id: gid,
                message_thread_id: topic_id,
                field => File.open(tempfile.path)
              })
            end
          elsif att.download_url.present?
            HTTParty.post(url, body: {
              chat_id: gid,
              message_thread_id: topic_id,
              field => att.download_url
            })
          end

    if res&.success? && res.parsed_response['ok']
      tg_id = res.parsed_response.dig('result', 'message_id')
      attrs = (message.additional_attributes || {}).merge('telegram_message_id' => tg_id)
      message.update_column(:additional_attributes, attrs)
    end
  rescue StandardError => e
    Rails.logger.warn "Failed to send #{field} to Telegram: #{e.class}"
  end
end
