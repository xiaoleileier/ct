# frozen_string_literal: true

class Webhooks::TelegramRelayController < ApplicationController
  before_action :authenticate_user!, :require_account_admin, except: :process_payload

  def require_account_admin
    id = params[:account_id]
    return head :forbidden unless id.to_s.match?(/\A[1-9]\d*\z/)

    head :forbidden unless current_user.account_users.exists?(account_id: id, role: :administrator)
  end

  def relay_secret(token)
    OpenSSL::HMAC.hexdigest('SHA256', Rails.application.secret_key_base, "telegram-relay:#{token}")
  end

  def topic_conversation(chat_id, thread_id)
    return if chat_id.blank? || thread_id.blank?

    signature = request.headers['X-Telegram-Bot-Api-Secret-Token'].to_s
    return if signature.blank?

    matches = Conversation.includes(:account).where("additional_attributes ->> 'telegram_topic_id' = ?", thread_id.to_s).select do |item|
      account = item.account
      Telegram::ForumRelayService.configured?(account) && Telegram::ForumRelayService.group_id(account).to_s == chat_id.to_s &&
        ActiveSupport::SecurityUtils.secure_compare(signature, relay_secret(Telegram::ForumRelayService.bot_token(account)))
    end
    matches.first if matches.one?
  end

  private :require_account_admin, :relay_secret, :topic_conversation

  def process_payload
    return head :unauthorized if request.headers['X-Telegram-Bot-Api-Secret-Token'].blank?

    if params[:callback_query].present?
      handle_callback_query(params[:callback_query])
      return head :ok
    end

    if params[:edited_message].present?
      handle_edited_message(params[:edited_message])
      return head :ok
    end

    msg = params[:message]
    return head :ok if msg.blank?
    return head :ok if msg.dig(:from, :is_bot)
    return reply_with_telegram_id(msg) if msg.dig(:chat, :type) == 'private'

    chat_id = msg.dig(:chat, :id).to_s
    thread_id = msg[:message_thread_id]
    return head :ok if thread_id.blank?

    conversation = topic_conversation(chat_id, thread_id)
    return head :ok if conversation.blank?

    account = conversation.account
    return head :ok unless Telegram::ForumRelayService.configured?(account)

    expected_group_id = Telegram::ForumRelayService.group_id(account).to_s
    return head :ok unless chat_id == expected_group_id

    return head :ok if msg[:sender_chat].present?

    @relay_agent = relay_agent(conversation, msg[:from])
    return head :ok unless @relay_agent

    # Auto ensure commands are registered for group scopes
    ensure_commands_registered(account, expected_group_id)

    # Sync forum topic closed / reopened actions from Telegram to Chatwoot
    if msg[:forum_topic_closed].present?
      conversation.resolved! unless conversation.resolved?
      return head :ok
    end

    if msg[:forum_topic_reopened].present?
      conversation.open! unless conversation.open?
      return head :ok
    end

    text = (msg[:text] || msg[:caption]).to_s.strip
    if text.start_with?('/')
      handle_telegram_command(conversation, thread_id, msg, text)
      return head :ok
    end

    process_telegram_reply(conversation, msg)

    head :ok
  rescue StandardError => e
    Rails.logger.error "Telegram relay webhook error: #{e.class.name}\n#{e.backtrace.first(5).join("\n")}"
    head :ok
  end

  # Private chats have no forum topic. Authenticate the bot before replying,
  # and never use a forwarded sender or a user-supplied ID as the destination.
  def reply_with_telegram_id(msg)
    id = msg.dig(:from, :id).to_s
    return head :ok unless id.match?(/\A[1-9]\d{0,18}\z/) && msg.dig(:chat, :id).to_s == id
    return head :ok if msg[:sender_chat].present? || msg[:text].blank?

    signature = request.headers['X-Telegram-Bot-Api-Secret-Token'].to_s
    return head :unauthorized unless signature.match?(/\A[a-f0-9]{64}\z/)

    bots = Account.active.where("settings ->> 'telegram_relay_bot_token' <> ''").select(:id, :settings)
    account = bots.find_each.find do |candidate|
      Telegram::ForumRelayService.enabled?(candidate) &&
        ActiveSupport::SecurityUtils.secure_compare(signature, relay_secret(Telegram::ForumRelayService.bot_token(candidate)))
    end
    return head :unauthorized unless account
    command = msg[:text].strip.split(/[@\s]/, 2).first
    show_help = command.start_with?('/') && !%w[/start /id].include?(command)
    key = "tg:private-id:#{account.id}:#{id}:#{show_help ? 'help' : 'id'}"
    return head :ok unless Redis::Alfred.set(key, '1', nx: true, ex: 3)

    text = "你的 Telegram 数字 ID：\n<code>#{id}</code>\n\n点击数字即可复制。查询 ID 不会自动授予客服权限。"
    if show_help
      text = "私聊可发送 /id 查询本人 ID。客服指令请在客服群中打开对应访客的话题后发送，私聊不会操作任何会话。\n\n#{text}"
    end
    result = HTTParty.post(Telegram::ForumRelayService.api_url('sendMessage', account),
                           body: { chat_id: id, text: text, parse_mode: 'HTML' }, timeout: 5)
    Rails.logger.warn("Telegram ID reply failed: HTTP #{result.code}") unless result.success?
    head :ok
  end

  private :reply_with_telegram_id

  def handle_callback_query(cq)
    cq_id = cq[:id]
    data = cq[:data].to_s
    msg = cq[:message]
    action, conv_id, param, nonce = data.split(':', 4)
    conversation = topic_conversation(msg.dig(:chat, :id), msg[:message_thread_id])
    return unless conversation && conv_id == conversation.id.to_s
    return unless msg[:message_id].present? && conversation.additional_attributes['telegram_card_message_id'].to_s == msg[:message_id].to_s

    account = conversation.account
    @relay_agent = relay_agent(conversation, cq[:from])
    return answer_callback(cq_id, '未授权', account: account) unless @relay_agent

    @card = Telegram::ForumRelayService.new(conversation: conversation)
    @menu = Telegram::ProfileMenu.new(conversation)
    result = profile_action(conversation, action, param, nonce, cq)
    answer_callback(cq_id, result.to_s.truncate(195), account: account, alert: !result.to_s.empty?)
  rescue StandardError => e
    Rails.logger.error "Callback query error: #{e.class.name}\n#{e.backtrace.first(3).join("\n")}"
    answer_callback(cq[:id], '操作失败', account: account, alert: true) if account
  end

  def profile_action(chat, action, param, nonce, cq)
    case action
    when 'main', 'cancel', 'info'
      @menu.cancel
      @card.edit_card(force: action == 'info') ? '' : '资料刷新失败，请使用 /info'
    when 'more'
      show_menu(@menu.more)
    when 'agents', 'replies'
      show_menu(@menu.choices(action, param.to_i.clamp(0, 1000)))
    when 'order', 'diagnose'
      detail = @menu.summary(action)
      detail.present? ? "站点上报，仅供参考\n#{detail}" : '暂无信息'
    when 'history'
      return '该访客未验证' unless chat.contact_inbox.hmac_verified?

      rows = Telegram::ProfileCard.history(chat).limit(5).pluck(:display_id, :status)
      rows.map { |id, status| "##{id} · #{Telegram::ProfileCard::STATUS.fetch(status, status)}" }.join("\n").presence || '暂无历史会话'
    when 'block', 'confirm_block'
      handle_block(chat, action, param)
    when 'preview', 'send'
      handle_canned(chat, action, param, nonce, cq)
    else
      chat.with_lock do
        next '资料卡已更新' unless chat.additional_attributes['telegram_card_message_id'].to_s == cq.dig(:message, :message_id).to_s
        if chat.assignee_id && chat.assignee_id != @relay_agent.id && %w[takeover resume].include?(action)
          next '会话已由其他客服接待，请使用转接客服'
        end

        update_reception(chat, action, param)
      end
    end
  end

  def show_menu(buttons)
    return '暂无可选项' unless buttons

    @card.edit_card(buttons: buttons) ? '' : '菜单更新失败，请使用 /info'
  end

  def handle_block(chat, action, nonce)
    return '该访客已被屏蔽' if chat.contact.blocked?
    return show_menu(@menu.confirmation(@relay_agent)) if action == 'block'

    chat.with_lock do
      next '确认已失效，请重新操作' unless Telegram::ProfileMenu.new(chat).consume(@relay_agent, nonce)

      chat.add_labels(['已拉黑'])
      chat.mute!
      raise ActiveRecord::RecordInvalid.new(chat.contact) unless chat.contact.reload.blocked?

      Telegram::RefreshProfileJob.perform_later(chat.id) unless chat.saved_change_to_status?
      '已屏蔽访客并关闭会话'
    end
  end

  def handle_canned(chat, action, param, nonce, cq)
    reply = chat.account.canned_responses.find_by(id: param)
    return '话术不存在' unless reply&.content.present?
    return '内容过长，请在后台确认发送' if reply.content.length > 1500

    if action == 'preview'
      buttons = @menu.confirmation(@relay_agent, reply)
      return @card.edit_card(buttons: buttons, preview: reply.content) ? '' : '预览失败，请重试'
    end
    result = process_telegram_reply(chat, { from: cq[:from], message_thread_id: cq.dig(:message, :message_thread_id),
                                            message_id: "quick_#{cq[:id]}", text: reply.content }) do
      Telegram::ProfileMenu.new(chat).consume(@relay_agent, nonce, reply)
    end
    return '仅原操作人可确认，或预览已过期' if result == :expired

    @card.edit_card
    result == true ? '已发送' : '未发送，请检查会话状态'
  end

  def update_reception(chat, action, param)
    return '该访客已被屏蔽' if chat.contact.blocked?

    case action
    when 'reopen'
      chat.open! if chat.resolved?
    when 'resolve'
      chat.resolved! unless chat.resolved?
    when 'takeover'
      chat.update!(status: :open, assignee: @relay_agent)
    when 'resume'
      return '当前无法开启 AI' unless chat.open? && chat.inbox.try(:captain_active?)

      chat.update!(status: :pending, assignee: nil)
    when 'assign'
      agent = chat.inbox.members.find_by(id: param)
      return '客服已不属于该收件箱' unless agent

      chat.update!(status: :open, assignee: agent)
    else
      return '菜单已更新，请使用 /info'
    end
    ''
  end

  private :profile_action, :show_menu, :handle_block, :handle_canned, :update_reception

  def answer_callback(cq_id, text, account:, alert: false)
    url = Telegram::ForumRelayService.api_url('answerCallbackQuery', account)
    HTTParty.post(url, body: {
      callback_query_id: cq_id,
      text: text.presence,
      show_alert: alert
    }.compact, timeout: 5)
  rescue StandardError => e
    Rails.logger.warn "Failed to answer callback query: #{e.class.name}"
  end

  def handle_edited_message(edited_msg)
    chat_id = edited_msg.dig(:chat, :id).to_s
    thread_id = edited_msg[:message_thread_id]
    return if thread_id.blank?

    conversation = topic_conversation(chat_id, thread_id)
    return if conversation.blank?

    return if edited_msg[:sender_chat].present?

    agent = relay_agent(conversation, edited_msg[:from])
    return unless agent

    tg_msg_id = edited_msg[:message_id]
    target_msg = conversation.messages.where(source_id: "telegram_#{tg_msg_id}").last
    return if target_msg.blank?
    return unless target_msg.sender == agent
    return unless target_msg.content_attributes['telegram_sender_id'] == edited_msg.dig(:from, :id).to_s

    new_text = (edited_msg[:text] || edited_msg[:caption]).to_s.strip
    return if new_text.blank?

    target_msg.update!(content: new_text)
  rescue StandardError => e
    Rails.logger.warn "Failed to handle edited message: #{e.class.name}"
  end

  def handle_telegram_command(conversation, thread_id, msg, text)
    parts = text.split(/\s+/, 2)
    cmd = parts.first.to_s.downcase.sub(%r{^/}, '').sub(/@\w+$/, '')
    cmd_args = parts.second.to_s.strip
    account = conversation.account

    case cmd
    when 'resolve', 'close', '解决'
      conversation.resolved! unless conversation.resolved?
      true
    when 'reopen', 'open', '重开'
      conversation.open! unless conversation.open? || conversation.contact.blocked?
      true
    when 'info', 'user', 'profile', '用户信息'
      card = Telegram::ForumRelayService.new(conversation: conversation)
      card.send_initial_profile_card(thread_id) unless card.edit_card(force: true)
      true
    when 'assign', '转接', '分配'
      handle_assign_command(conversation, thread_id, cmd_args) unless conversation.contact.blocked?
      true
    when 'block', 'mute', '拉黑', '屏蔽'
      service = Telegram::ForumRelayService.new(conversation: conversation)
      service.send_initial_profile_card(thread_id) unless conversation.additional_attributes['telegram_card_message_id']
      buttons = Telegram::ProfileMenu.new(conversation).confirmation(@relay_agent)
      note = service.edit_card(buttons: buttons) ? '请在资料卡上确认屏蔽，60 秒内有效。' : '未屏蔽，请用 /info 刷新资料卡。'
      send_bot_topic_message(conversation, thread_id, note)
      true
    when 'bind', '绑定'
      true
    when 'del', 'recall', '撤回', '删除'
      handle_delete_command(conversation, thread_id, msg)
      true
    when 'note', '备注'
      if cmd_args.present?
        agent = @relay_agent
        conversation.messages.create!(
          account: account,
          inbox: conversation.inbox,
          message_type: :activity,
          private: true,
          content: cmd_args,
          sender: agent
        )
        send_bot_topic_message(conversation, thread_id, "📝 <b>内部私密备注已记录 (仅客服可见)</b>:\n#{CGI.escapeHTML(cmd_args)}")
      else
        send_bot_topic_message(conversation, thread_id, "⚠️ 请提供备注内容，例如: <code>/note 客户反馈香港02节点超时</code>")
      end
      true
    when 'tag', 'label', '标签'
      if cmd_args.present?
        labels = cmd_args.split(/[,，\s]+/).map(&:strip).reject(&:blank?)
        conversation.add_labels(labels)
        send_bot_topic_message(conversation, thread_id, "🏷️ <b>已添加会话标签</b>: #{CGI.escapeHTML(labels.join(', '))}")
      else
        send_bot_topic_message(conversation, thread_id, "⚠️ 请提供标签名，例如: <code>/tag 节点故障, 充值未到账</code>")
      end
      true
    when 'canned', 'quick', '快捷回复', '话术'
      canned_list = account.canned_responses.order(:short_code).limit(25)
      if canned_list.any?
        lines = canned_list.map do |cr|
          "• <code>/#{cr.short_code}</code> : #{CGI.escapeHTML(cr.content.truncate(45))}"
        end
        send_bot_topic_message(conversation, thread_id, "📋 <b>快捷预设话术列表</b> (直接发送 <code>/快捷码</code> 即可发给客户):\n\n#{lines.join("\n")}")
      else
        send_bot_topic_message(conversation, thread_id, "📋 暂无预设快捷话术，可在 Chatwoot 后台【设置 -> 快捷回复】中添加。")
      end
      true
    when 'help', '帮助'
      help_text = <<~HELP.strip
        💡 <b>Telegram 客服操作指令与快捷键指南</b>

        • <b>直接回复</b>: 发送文字/图片/动图/语音/文件，直接同步回复客户
        • <b>内联按钮</b>: 话题顶部卡片自带 <code>[刷新资料]</code> <code>[解决并关闭]</code> <code>[更多操作]</code>
        • <code>/resolve</code>: 解决并关闭当前会话
        • <code>/reopen</code>: 重新打开已关闭会话
        • <code>/info</code>: 重新调出客户画像与订阅详情卡片
        • <code>/assign &lt;客服&gt;</code>: 将会话转接给指定客服 (如 <code>/assign 张三</code>)
        • <code>/block</code>: 在资料卡二次确认后屏蔽访客并关闭会话
        • <code>/del</code>: 撤回消息 (回复某条消息并发送 <code>/del</code>)
        • <code>/canned</code>: 查看所有快捷预设话术列表
        • <code>/&lt;快捷码&gt;</code>: 直接发送预设话术给客户 (如 <code>/clash</code>)
        • <code>/note &lt;内容&gt;</code>: 添加客服内部私密备注 (客户不可见)
        • <code>/tag &lt;标签&gt;</code>: 为会话打标签 (如 <code>/tag 充值问题</code>)
        • <code>/help</code>: 查看本指令帮助
      HELP
      send_bot_topic_message(conversation, thread_id, help_text)
      true
    else
      canned = account.canned_responses.find_by('lower(short_code) = ?', cmd)
      return true unless canned

      process_telegram_reply(conversation, msg.merge(text: canned.content))
      true
    end
  end

  def handle_assign_command(conversation, thread_id, cmd_args)
    users = conversation.inbox.members.to_a

    if cmd_args.blank?
      lines = users.map { |u| "• <code>/assign #{CGI.escapeHTML(u.email)}</code> (#{CGI.escapeHTML(u.name)})" }
      send_bot_topic_message(conversation, thread_id, "👥 <b>可用客服列表</b>:\n\n#{lines.join("\n")}\n\n💡 <i>提示: 发送 <code>/assign &lt;邮箱或名字&gt;</code> 即可转接。</i>")
      return
    end

    query = cmd_args.downcase.sub(/^@/, '')
    target_user = users.find do |u|
      u.email.to_s.downcase == query ||
        u.email.to_s.downcase.split('@').first == query ||
        u.name.to_s.downcase.include?(query) ||
        u.custom_attributes&.dig('telegram_username').to_s.downcase == query
    end

    if target_user.present?
      conversation.update!(assignee: target_user, status: :open)
      send_bot_topic_message(conversation, thread_id, "🤝 <b>会话已成功转接！</b>\n当前会话已指派给客服: <b>#{CGI.escapeHTML(target_user.name)}</b> (<code>#{target_user.email}</code>)")
    else
      send_bot_topic_message(conversation, thread_id, "⚠️ 未找到匹配的客服【#{CGI.escapeHTML(cmd_args)}】，可发送 <code>/assign</code> 查看全部客服列表。")
    end
  end

  def handle_delete_command(conversation, thread_id, msg)
    account = conversation.account
    reply_msg = msg[:reply_to_message]
    unless reply_msg.present?
      send_bot_topic_message(conversation, thread_id, "⚠️ 请<b>引用/回复</b>您要撤回的那条消息，并输入 <code>/del</code>。")
      return
    end

    target_tg_id = reply_msg[:message_id]
    target_msg = conversation.messages.where("source_id = ? OR additional_attributes ->> 'telegram_message_id' = ?", "telegram_#{target_tg_id}", target_tg_id.to_s).last

    if target_msg.present?
      target_msg.update!(content: I18n.t('conversations.messages.deleted'), content_attributes: { deleted: true })
      target_msg.attachments.destroy_all rescue nil
    end

    gid = Telegram::ForumRelayService.group_id(account)
    HTTParty.post(Telegram::ForumRelayService.api_url('deleteMessage', account), body: { chat_id: gid, message_id: target_tg_id }) rescue nil
    HTTParty.post(Telegram::ForumRelayService.api_url('deleteMessage', account), body: { chat_id: gid, message_id: msg[:message_id] }) rescue nil
  end

  def relay_agent(conversation, from)
    return if from.blank? || from[:is_bot] || !from[:id].to_s.match?(/\A[1-9]\d*\z/)

    account = conversation.account
    mapping = account.settings['telegram_relay_bindings'].to_s.lines.map(&:strip).find { |line| line.start_with?("#{from[:id]}=") }
    return unless mapping

    member = account.account_users.find_by(user_id: mapping.split('=').last)
    member.user if member && (member.administrator? || conversation.inbox.members.exists?(member.user_id))
  end

  def self.register_telegram_commands(bot_token, group_id = nil)
    return { 'ok' => false, 'error' => '未配置 Telegram 机器人 Token' } if bot_token.blank?

    commands = [
      { command: 'resolve', description: '✅ 解决并关闭当前会话' },
      { command: 'info', description: '📊 刷新客户画像与订阅详情' },
      { command: 'assign', description: '👥 会话转接: /assign <客服名或邮箱>' },
      { command: 'block', description: '🚫 拉黑并屏蔽访客: /block' },
      { command: 'del', description: '🗑️ 撤回消息: 回复消息发送 /del' },
      { command: 'reopen', description: '🔄 重新打开已解决会话' },
      { command: 'canned', description: '📋 查看快捷回复话术列表' },
      { command: 'note', description: '📝 内部私密备注: /note 内容' },
      { command: 'tag', description: '🏷️ 会话标签: /tag 节点故障' },
      { command: 'help', description: '💡 客服指令操作帮助指南' }
    ]

    scopes = [
      { type: 'all_private_chats' },
      { type: 'default' },
      { type: 'all_group_chats' },
      { type: 'all_chat_administrators' }
    ]

    if group_id.present?
      scopes << { type: 'chat', chat_id: group_id }
      scopes << { type: 'chat_administrators', chat_id: group_id }
    end

    private_commands = [
      { command: 'id', description: '查看我的 Telegram 数字 ID' },
      { command: 'help', description: '如何使用客服指令' }
    ]
    results = []
    scopes.each do |scope|
      menu = %w[default all_private_chats].include?(scope[:type]) ? private_commands : commands
      res = HTTParty.post(
        "https://api.telegram.org/bot#{bot_token}/setMyCommands",
        headers: { 'Content-Type' => 'application/json' },
        body: { commands: menu, scope: scope }.to_json
      )
      results << (res.parsed_response || {}) rescue nil
    end

    { 'ok' => true, 'scopes_updated' => scopes.size, 'results' => results }
  rescue StandardError => e
    Rails.logger.warn "Failed to register telegram commands: #{e.class.name}"
    { 'ok' => false, 'error' => e.class.name }
  end

  def sync_commands
    account = Account.find_by(id: params[:account_id]) if params[:account_id].present?
    bot_token = params[:bot_token].presence || Telegram::ForumRelayService.bot_token(account)
    group_id = params[:group_id].presence || Telegram::ForumRelayService.group_id(account)
    return render json: { ok: false, error: '未配置 Telegram 机器人 Token' }, status: :unprocessable_entity if bot_token.blank?

    res = self.class.register_telegram_commands(bot_token, group_id)
    render json: { ok: res['ok'] == true, telegram_response: res }
  rescue StandardError => e
    render json: { ok: false, error: e.class.name }, status: :unprocessable_entity
  end

  def setup_webhook
    account = Account.find_by(id: params[:account_id]) if params[:account_id].present?
    bot_token = params[:bot_token].presence || Telegram::ForumRelayService.bot_token(account)
    group_id = params[:group_id].presence || Telegram::ForumRelayService.group_id(account)
    return render json: { ok: false, error: '未配置 Telegram 机器人 Token' }, status: :unprocessable_entity if bot_token.blank?

    frontend_url = ENV.fetch('FRONTEND_URL')
    webhook_url = "#{frontend_url}/webhooks/telegram_relay"

    res = HTTParty.post("https://api.telegram.org/bot#{bot_token}/setWebhook", body: {
      url: webhook_url,
      secret_token: relay_secret(bot_token),
      allowed_updates: %w[message edited_message callback_query].to_json
    })

    # Auto register / command menu in Telegram across all scopes
    self.class.register_telegram_commands(bot_token, group_id)

    render json: {
      ok: res.parsed_response['ok'] == true,
      webhook_url: webhook_url,
      telegram_response: res.parsed_response
    }
  rescue StandardError => e
    render json: { ok: false, error: e.class.name }, status: :unprocessable_entity
  end

  def check_status
    account = Account.find_by(id: params[:account_id]) if params[:account_id].present?
    bot_token = params[:bot_token].presence || Telegram::ForumRelayService.bot_token(account)
    group_id = params[:group_id].presence || Telegram::ForumRelayService.group_id(account)
    return render json: { configured: false, ok: false, error: '尚未配置 Telegram 机器人 Token' } if bot_token.blank?

    bot_res = HTTParty.get("https://api.telegram.org/bot#{bot_token}/getMe")
    unless bot_res.parsed_response['ok']
      return render json: { configured: false, ok: false, error: "Bot Token 无效: #{bot_res.parsed_response['description']}" }
    end

    bot_info = bot_res.parsed_response['result']
    webhook_res = HTTParty.get("https://api.telegram.org/bot#{bot_token}/getWebhookInfo").parsed_response['result']

    # Fetch and ensure bot commands are registered
    commands_res = HTTParty.get("https://api.telegram.org/bot#{bot_token}/getMyCommands?scope=%7B%22type%22:%22all_group_chats%22%7D").parsed_response
    commands = commands_res['ok'] ? commands_res['result'] : []
    if commands.blank?
      self.class.register_telegram_commands(bot_token, group_id)
      commands_res = HTTParty.get("https://api.telegram.org/bot#{bot_token}/getMyCommands?scope=%7B%22type%22:%22all_group_chats%22%7D").parsed_response
      commands = commands_res['ok'] ? commands_res['result'] : []
    end

    group_check = {}
    if group_id.present?
      chat_res = HTTParty.get("https://api.telegram.org/bot#{bot_token}/getChat?chat_id=#{group_id}").parsed_response
      if chat_res['ok']
        chat = chat_res['result']
        member_url = "https://api.telegram.org/bot#{bot_token}/getChatMember?chat_id=#{group_id}&user_id=#{bot_info['id']}"
        member_res = HTTParty.get(member_url).parsed_response

        member = member_res['result'] if member_res['ok']
        status = member&.[]('status')

        group_check = {
          valid: true,
          title: chat['title'],
          type: chat['type'],
          is_forum: chat['is_forum'] == true,
          bot_is_admin: %w[administrator creator].include?(status),
          can_manage_topics: member&.[]('can_manage_topics') == true || status == 'creator'
        }
      else
        group_check = {
          valid: false,
          error: chat_res['description']
        }
      end
    end

    render json: {
      configured: true,
      ok: true,
      bot: bot_info,
      webhook: webhook_res,
      commands: commands,
      group_id: group_id,
      group: group_check
    }
  rescue StandardError => e
    render json: { configured: false, ok: false, error: e.class.name }
  end

  private

  def ensure_commands_registered(account, group_id)
    bot_token = Telegram::ForumRelayService.bot_token(account)
    return if bot_token.blank?

    cache_key = "tg_commands_registered_v5_#{Digest::MD5.hexdigest("#{bot_token}_#{group_id}")}"
    return if Rails.cache.exist?(cache_key)

    self.class.register_telegram_commands(bot_token, group_id)
    Rails.cache.write(cache_key, true, expires_in: 1.day)
  rescue StandardError => e
    Rails.logger.warn "Failed to auto-register telegram commands: #{e.class.name}"
  end

  def send_bot_topic_message(conversation, thread_id, html_text)
    account = conversation.account
    bot_token = Telegram::ForumRelayService.bot_token(account)
    group_id = Telegram::ForumRelayService.group_id(account)
    return if bot_token.blank? || group_id.blank?

    HTTParty.post("https://api.telegram.org/bot#{bot_token}/sendMessage", body: {
      chat_id: group_id,
      message_thread_id: thread_id,
      text: html_text,
      parse_mode: 'HTML'
    })
  rescue StandardError => e
    Rails.logger.warn "Failed to send bot topic message: #{e.class.name}"
  end

  def process_telegram_reply(conversation, msg)
    text = msg[:text] || msg[:caption]
    photo_array = msg[:photo]
    animation = msg[:animation]
    # Telegram sends both animation and document for GIF messages; avoid duplicate
    document = msg[:document] unless animation.present?
    sticker = msg[:sticker]
    voice = msg[:voice]
    audio = msg[:audio]
    video = msg[:video]
    location = msg[:location]

    if location.present? && text.blank?
      text = "📍 位置: 纬度 #{location[:latitude]}, 经度 #{location[:longitude]}"
    end

    from = msg[:from] || {}
    agent = @relay_agent
    return unless agent

    from_full_name = [from[:first_name], from[:last_name]].compact.join(' ').strip
    tg_name = from_full_name.presence || (from[:username].present? ? "@#{from[:username]}" : "TG-#{from[:id].to_s.last(4)}")

    default_content = if photo_array.present?
                        '[图片]'
                      elsif animation.present?
                        '[动图]'
                      elsif sticker.present?
                        sticker[:emoji].presence || '[贴纸表情]'
                      elsif voice.present? || audio.present?
                        '[语音消息]'
                      elsif video.present?
                        '[视频]'
                      elsif document.present?
                        '[附件]'
                      end

    raw_content = text.presence || default_content
    final_content = raw_content.presence
    return if final_content.blank? || conversation.contact.blocked?

    message = conversation.messages.build(
      account: conversation.account,
      inbox: conversation.inbox,
      message_type: :outgoing,
      content: final_content,
      sender: agent,
      source_id: "telegram_#{msg[:message_id]}",
      content_attributes: {
        telegram_sender_id: from[:id].to_s,
        telegram_sender_username: from[:username].to_s,
        telegram_sender_name: tg_name
      }
    )

    attach_photo(message, photo_array) if photo_array.present?
    attach_animation(message, animation) if animation.present?
    attach_sticker(message, sticker) if sticker.present?
    attach_document(message, document) if document.present?
    attach_voice(message, voice || audio) if (voice || audio).present?
    attach_video(message, video) if video.present?

    # If visual media without custom caption, clear text bubble so only photo/video renders cleanly
    if message.attachments.any? { |att| att.image? || att.video? } && msg[:text].blank? && msg[:caption].blank?
      message.content = nil
    end

    result = conversation.with_lock do
      next if conversation.contact.blocked? || conversation.messages.exists?(source_id: message.source_id)
      next :expired if block_given? && !yield

      if conversation.assignee_id && conversation.assignee_id != agent.id
        next :conflict
      end

      conversation.update!(status: :open, assignee: agent) unless conversation.open? && conversation.assignee_id == agent.id
      message.save!
    end
    send_bot_topic_message(conversation, msg[:message_thread_id], '其他客服正在接待，请先通过更多操作转接。') if result == :conflict
    result
  end

  def attach_photo(message, photo_array)
    best_photo = photo_array.last
    return unless best_photo

    download_and_attach(message, best_photo[:file_id], :image, "photo_#{Time.current.to_i}.jpg")
  end

  def attach_animation(message, animation)
    return unless animation

    file_id = animation[:file_id]
    mime_type = animation[:mime_type].to_s.downcase
    # Telegram animations are either video/mp4 (H.264 animation without sound) or image/gif
    file_type = (mime_type == 'image/gif' || animation[:file_name].to_s.downcase.end_with?('.gif')) ? :image : :video
    ext = file_type == :image ? 'gif' : 'mp4'
    custom_filename = animation[:file_name].presence || "animation_#{Time.current.to_i}.#{ext}"

    download_and_attach(message, file_id, file_type, custom_filename)
  end

  def attach_sticker(message, sticker)
    return unless sticker

    # Telegram stickers provide thumbnail (or thumb in older API) which is always a valid webp/jpg image.
    # For static webp stickers, file_id itself is a valid webp image.
    best_file_id = if sticker[:is_animated] || sticker[:is_video]
                     sticker.dig(:thumbnail, :file_id) || sticker.dig(:thumb, :file_id)
                   else
                     sticker[:file_id] || sticker.dig(:thumbnail, :file_id) || sticker.dig(:thumb, :file_id)
                   end

    return unless best_file_id

    download_and_attach(message, best_file_id, :image, "sticker_#{Time.current.to_i}.webp")
  end

  def attach_document(message, document)
    return unless document

    file_id = document[:file_id]
    mime_type = document[:mime_type].to_s.downcase
    file_name = document[:file_name].to_s

    # Smart detect file type from mime_type or file extension
    file_type = if mime_type.start_with?('image/') || file_name.match?(/\.(jpe?g|png|gif|webp|bmp|svg)$/i)
                  :image
                elsif mime_type.start_with?('video/') || file_name.match?(/\.(mp4|mov|avi|mkv|webm)$/i)
                  :video
                elsif mime_type.start_with?('audio/') || file_name.match?(/\.(mp3|ogg|wav|m4a|aac)$/i)
                  :audio
                else
                  :file
                end

    custom_filename = document[:file_name].presence || "file_#{Time.current.to_i}"
    download_and_attach(message, file_id, file_type, custom_filename)
  end

  def attach_voice(message, voice_obj)
    return unless voice_obj

    download_and_attach(message, voice_obj[:file_id], :audio, "voice_#{Time.current.to_i}.ogg")
  end

  def attach_video(message, video_obj)
    return unless video_obj

    download_and_attach(message, video_obj[:file_id], :video, video_obj[:file_name] || "video_#{Time.current.to_i}.mp4")
  end

  def download_and_attach(message, file_id, file_type, custom_filename = nil)
    bot_token = Telegram::ForumRelayService.bot_token(message.account)
    file_info = HTTParty.get("https://api.telegram.org/bot#{bot_token}/getFile?file_id=#{file_id}")
    return unless file_info.success? && file_info.parsed_response['ok']

    file_path = file_info.parsed_response.dig('result', 'file_path')
    return if file_path.blank?

    download_url = "https://api.telegram.org/file/bot#{bot_token}/#{file_path}"
    downloaded_file = Down.download(download_url)

    path_filename = File.basename(file_path) if file_path.present?
    filename = custom_filename || (path_filename.present? && !path_filename.start_with?('file_') ? path_filename : nil) || downloaded_file.original_filename || "attachment_#{Time.current.to_i}"
    content_type = downloaded_file.content_type || 'application/octet-stream'
    content_type = 'image/webp' if filename.ends_with?('.webp') && content_type == 'application/octet-stream'
    content_type = 'image/gif' if filename.ends_with?('.gif') && content_type == 'application/octet-stream'
    content_type = 'video/mp4' if filename.ends_with?('.mp4') && content_type == 'application/octet-stream'

    message.attachments.new(
      account_id: message.account_id,
      file_type: file_type,
      file: {
        io: downloaded_file,
        filename: filename,
        content_type: content_type
      }
    )
  rescue StandardError => e
    Rails.logger.warn "Failed to download and attach file from Telegram: #{e.class.name}"
  end
end
