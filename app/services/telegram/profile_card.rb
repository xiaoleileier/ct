# frozen_string_literal: true

class Telegram::ProfileCard
  STATUS = { 'open' => '处理中', 'pending' => '待处理', 'resolved' => '已解决', 'snoozed' => '已暂停' }.freeze

  def self.history(chat)
    chat.contact_inbox.conversations.where(inbox_id: chat.inbox_id, contact_id: chat.contact_id)
        .where('id < ?', chat.id).reorder(id: :desc)
  end

  def initialize(conversation, snapshot)
    @conversation = conversation
    @contact = conversation.contact
    @inbox = conversation.inbox
    @attrs = @contact.custom_attributes || {}
    @data = snapshot.presence || @attrs
    @stale = snapshot['stale']
  end

  def text
    [heading, subscription, details].compact.join("\n\n")
  end

  private

  def value(raw)
    CGI.escapeHTML(raw.to_s.squish.truncate(72, omission: '…')) if raw.present? || raw == 0
  end

  def row(label, raw)
    content = value(raw)
    "#{label}　#{content}" if content
  end

  def self.email(contact)
    [contact.email, contact.name, contact.identifier, contact.custom_attributes&.dig('user_id')].find do |candidate|
      URI::MailTo::EMAIL_REGEXP.match?(candidate.to_s)
    end
  end

  def email
    @email ||= self.class.email(@contact)
  end

  def heading
    state = STATUS.fetch(@conversation.status, '待处理')
    state = 'Captain AI 接待' if @conversation.pending? && @inbox.try(:captain_active?)
    agent = value(@conversation.assignee&.name)
    title = ["<b>##{@conversation.display_id}　#{value(@inbox.name)}</b>", state, agent].compact.join(' · ')
    name = @contact.name.presence || email || '新访客'
    address = value(email) unless name.casecmp?(email.to_s)
    [title, "<b>#{value(name)}</b>", address, value(@contact.phone_number)].compact.join("\n")
  end

  def subscription
    plan = value(@data['plan'])
    percent = @data['traffic_percent'].to_s.delete_suffix('%')
    warning = %w[disabled suspended banned 已停用 已封禁].include?(@data['account_status']) || percent.to_f >= 100
    summary = [(warning ? '⚠️' : nil), plan && "<b>#{plan}</b>", value(@data['account_status']),
               row('余额', @data['balance'])].compact.join(' · ')
    dates = [row('到期', @data['expire_time']), row('重置日', @data['reset_day'])].compact.join(' · ')
    lines = [summary.presence, dates.presence, *traffic]
    if percent.match?(/\A\d+(?:\.\d+)?\z/)
      filled = (percent.to_f.clamp(0, 100) / 10).round
      lines << "<code>#{'▰' * filled}#{'▱' * (10 - filled)}</code>  #{value(percent)}%"
    end
    lines << '<i>刷新失败，显示上次同步的数据</i>' if @stale
    lines.compact.join("\n").presence
  end

  def traffic
    used = row('已用', @data['used_traffic'])
    total = value(@data['total_traffic'])
    usage = used ? [used, total].compact.join(' / ') : row('总量', total)
    left = row('剩余', @data['remaining_traffic'])
    [usage, left]
  end

  def details
    uid = @contact.identifier.presence || @attrs['user_id']
    uid = nil if [email, @contact.name].include?(uid)
    location = (@contact.additional_attributes || {}).values_at('city', 'country_name').compact_blank.join(' · ')
    device = @attrs.values_at('device_platform', 'device_name', 'app_version').compact_blank.uniq.join(' · ')
    site = @data['site_name'] unless @data['site_name'] == @inbox.name
    lines = [
      row('用户 ID', uid),
      row('站点', site), row('设备', device), row('设备上限', @data['device_limit']),
      row('注册', @attrs['registered_at']), row('地区', location), source_page,
      row('标签', @conversation.label_list.join(' · ')), previous_chat, row('同步', @data['last_sync_at'])
    ].compact
    "<blockquote expandable>#{lines.join("\n")}</blockquote>" if lines.any?
  end

  def source_page
    source = @conversation.additional_attributes&.dig('referer').to_s.split(/[?#]/).first
    return if source.blank? || source.size > 1024

    uri = URI.parse(source)
    return unless uri.is_a?(URI::HTTP) && uri.host.present? && !uri.userinfo

    %(<a href="#{CGI.escapeHTML(source)}">来源页面 · #{value(uri.host)}</a>)
  rescue URI::InvalidURIError
    nil
  end

  def previous_chat
    link = @conversation.contact_inbox
    return unless link&.hmac_verified?

    previous = self.class.history(@conversation).first
    return unless previous

    hints = previous.custom_attributes.to_h.slice('support_category', 'connection_status').values
    row('上次会话', ["##{previous.display_id}", STATUS[previous.status], *hints].compact.join(' · '))
  end
end
