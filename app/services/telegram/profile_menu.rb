# frozen_string_literal: true

class Telegram::ProfileMenu
  PAGE_SIZE = 6
  ORDER = { 'latest_order_no' => '最近订单', 'latest_order_status' => '订单状态', 'pending_orders' => '待支付', 'open_tickets' => '未关闭工单' }.freeze
  DIAGNOSTICS = {
    'device_platform' => '系统', 'device_name' => '设备', 'app_version' => '版本', 'app_channel' => '渠道',
    'device_limit' => '设备限制', 'site_domain' => '访问域名', 'connection_status' => '连接', 'proxy_mode' => '代理',
    'diagnostic_code' => '诊断码', 'support_entry' => '入口', 'support_category' => '分类'
  }.freeze

  def initialize(conversation)
    @chat = conversation
    @contact = conversation.contact
    @link = conversation.contact_inbox
    @attrs = @contact.custom_attributes || {}
  end

  def main(url)
    rows = [
      [reception, (@chat.resolved? ? nil : button('解决会话', 'resolve'))],
      [copy('复制邮箱', Telegram::ProfileCard.email(@contact)), button('刷新资料', 'info')],
      [history_button, (@contact.blocked? ? nil : button('更多操作', 'more'))],
      [{ text: '打开客服后台 ↗', url: url }]
    ]
    keyboard(rows)
  end

  def more
    return keyboard([[button('← 返回', 'main')]]) if @contact.blocked?

    uid = @contact.identifier.presence || @attrs['user_id'] if @link&.hmac_verified?
    rows = [
      [copy('复制用户 ID', uid), copy('复制会话编号', @chat.display_id)],
      [summary('order').presence && button('查看订单', 'order'), summary('diagnose').presence && button('诊断信息', 'diagnose')],
      [button('转接客服', 'agents'), (@chat.account.canned_responses.exists? ? button('快捷回复', 'replies') : nil)],
      [(@chat.open? && !@chat.assignee_id && @chat.inbox.try(:captain_active?) ? button('人工接管', 'takeover') : nil)],
      [button('屏蔽访客', 'block'), button('← 返回', 'main')]
    ]
    keyboard(rows)
  end

  def summary(action)
    fields = action == 'order' ? ORDER : DIAGNOSTICS
    data = action == 'order' ? @attrs : @attrs.merge(@chat.custom_attributes || {})
    fields.filter_map do |key, label|
      "#{label}：#{data[key].to_s.squish.truncate(48)}" if data[key].present?
    end.join("\n").truncate(195)
  end

  def choices(action, page)
    agents = action == 'agents'
    scope = agents ? @chat.inbox.members.order(:id) : @chat.account.canned_responses.order(:short_code)
    entries = scope.offset(page * PAGE_SIZE).limit(PAGE_SIZE + 1).to_a
    items = entries.first(PAGE_SIZE).map do |item|
      label = agents ? item.name : "/#{item.short_code} · #{item.content}"
      button(label.to_s.squish.truncate(24), agents ? 'assign' : 'preview', item.id)
    end
    rows = items.each_slice(agents ? 2 : 1).to_a
    nav = []
    nav << button('上一页', action, page - 1) if page.positive?
    nav << button('返回', 'more')
    nav << button('下一页', action, page + 1) if entries.size > PAGE_SIZE
    keyboard(rows << nav) if entries.any?
  end

  def confirmation(agent, reply = nil)
    nonce = SecureRandom.hex(8)
    Redis::Alfred.setex(confirmation_key, proof(agent, nonce, reply), 60)
    action = reply ? button('确认发送', 'send', "#{reply.id}:#{nonce}") : button('确认屏蔽并关闭', 'confirm_block', nonce)
    keyboard([[action, button('取消', 'cancel', nonce)]])
  end

  def consume(agent, nonce, reply = nil)
    return false if nonce.blank?

    script = "if redis.call('get',KEYS[1]) == ARGV[1] then return redis.call('del',KEYS[1]) else return 0 end"
    $alfred.with { |redis| redis.eval(script, keys: [confirmation_key], argv: [proof(agent, nonce, reply)]) == 1 }
  end

  def cancel
    Redis::Alfred.delete(confirmation_key)
  end

  private

  def proof(agent, nonce, reply)
    Digest::SHA256.hexdigest([agent.id, nonce, @chat.status, @chat.assignee_id, @contact.id, reply&.id, reply&.content].to_json)
  end

  def confirmation_key
    "tg:confirm:#{@chat.id}:#{@chat.additional_attributes['telegram_card_message_id']}"
  end

  def keyboard(rows)
    { inline_keyboard: rows.map(&:compact).reject(&:empty?) }
  end

  def button(text, action, param = nil)
    { text: text, callback_data: [action, @chat.id, param].compact.join(':') }
  end

  def copy(text, value)
    return if value.blank? || value.to_s.length > 256

    { text: text, copy_text: { text: value.to_s } }
  end

  def reception
    return button('重新打开', 'reopen') if @chat.resolved? && !@contact.blocked?
    return if @chat.resolved?
    return button('恢复 AI', 'resume') if @chat.open? && @chat.inbox.try(:captain_active?)
    return if @chat.open? && @chat.assignee_id

    button('人工接管', 'takeover')
  end

  def history_button
    return unless @link&.hmac_verified?

    button('历史会话', 'history') if Telegram::ProfileCard.history(@chat).exists?
  end
end
