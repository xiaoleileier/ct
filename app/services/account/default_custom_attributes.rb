# frozen_string_literal: true

class Account::DefaultCustomAttributes
  CONTACT = {
    plan: '当前套餐',
    expire_time: '到期时间',
    used_traffic: '已用流量',
    remaining_traffic: '剩余流量',
    total_traffic: '总流量',
    traffic_percent: '流量使用率(%)',
    balance: '账户余额',
    account_status: '账号状态',
    login_email: '登录邮箱',
    login_name: '登录昵称',
    user_id: '用户 ID',
    site_name: '所属站点',
    registered_at: '注册时间',
    last_sync_at: '最后同步时间',
    app_version: '客户端版本',
    app_channel: '客户端渠道',
    device_platform: '设备系统',
    device_name: '设备名称',
    reset_day: '流量重置日',
    device_limit: '设备数限制',
    commission_balance: '返利余额',
    plan_id: '套餐 ID',
    last_login_at: '最近登录时间',
    telegram_id: '绑定 Telegram',
    site_domain: '访问域名',
    auto_renewal: '自动续费',
    latest_order_no: '最近订单号',
    latest_order_status: '最近订单状态',
    pending_orders: '待支付订单数',
    open_tickets: '未关闭工单数'
  }.freeze

  CONVERSATION = {
    current_page: '当前页面',
    support_entry: '客服入口',
    connection_status: '连接状态',
    proxy_mode: '代理模式',
    diagnostic_code: '诊断码',
    support_category: '咨询分类'
  }.freeze

  NUMBER_KEYS = %i[traffic_percent pending_orders open_tickets].freeze

  DEFAULTS = { contact_attribute: CONTACT, conversation_attribute: CONVERSATION }.flat_map do |model, fields|
    fields.map do |key, name|
      {
        attribute_model: model.to_s,
        attribute_key: key.to_s,
        attribute_display_name: name,
        attribute_display_type: NUMBER_KEYS.include?(key) ? 'number' : 'text'
      }.freeze
    end
  end.freeze

  def self.create_missing(account_ids)
    rows = account_ids.flat_map do |account_id|
      DEFAULTS.map { |attributes| attributes.merge(account_id: account_id) }
    end

    CustomAttributeDefinition.insert_all(rows, unique_by: :attribute_key_model_index, returning: false)
  end
end
