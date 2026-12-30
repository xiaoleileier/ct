class Captain::Conversation::AccountDiagnosis
  PAYMENT = /支付|付款|订单|扣款|没到账|未到账|未入账|payment|charged|order status/i
  CONNECTION = /连不上|无法连接|用不了|无法使用|没法用|没有节点|没节点|节点为空|节点不显示|(?:速度|网速).{0,4}慢|很卡|掉线|订阅失效/
  DEVICE = /设备.*(?:限制|超限|数量|几台)|几台.*设备/
  DIRECT = {
    'reset_day' => ['流量重置日', /重置日|流量.*重置|重置.*流量/],
    'auto_renewal' => ['自动续费', /自动续费.*(?:开启|开通|状态|开了)|是否.*自动续费/],
    'expire_time' => ['到期时间', /到期时间|(?:什么时候|何时|哪天|几号)(?:到期|过期)|有效期.*(?:多久|何时|哪天)/],
    'remaining_traffic' => ['剩余流量', /剩余流量|流量.*(?:剩|还有)|还有多少流量/],
    'balance' => ['账户余额', /\A(?:请问|查询|查看)?(?:我|我的)?(?:账户)?余额(?:是多少|还有多少)?[？?。]*\z/],
    'account_status' => ['账户状态', /(?:账户|账号)状态/],
    'plan' => ['套餐', /\A(?:请问|查询|查看)?(?:我|我的)?(?:当前)?套餐(?:是什么|是多少|是哪个|叫什么)?[？?。]*\z/],
    'device_limit' => ['设备数限制', DEVICE]
  }.freeze

  def initialize(text, snapshot, reported)
    @text = text
    @verified = snapshot.present? && !snapshot['stale']
    @data = snapshot['stale'] ? {} : (@verified ? snapshot : reported)
    @prefix = @verified ? '' : '网站上报（可能有延迟）：'
  end

  def reply
    return connection_problem if @text.match?(CONNECTION)

    field, details = DIRECT.find { |_, (_, pattern)| @text.match?(pattern) }
    return unless field
    return '暂时没有可信的账户余额数据，请在个人中心核实，或联系人工客服。' if field == 'balance' && !@verified

    value = @data[field]
    value = nil if value.to_s.match?(%r{[\[\]()*<>]|://|www\.}i)
    return "暂时没有可用的#{details.first}数据，请在个人中心核实，或联系人工客服。" if value.blank?

    "#{@prefix}#{details.first}：#{value}。"
  end

  private

  def connection_problem
    status = @data['account_status'].to_s
    return "#{@prefix}账号状态为#{status}，请联系人工客服核实。" if status.match?(/\A(?:suspended|disabled|banned|已封禁|已停用|已暂停)\z/i)
    return "#{@prefix}套餐已于 #{@data['expire_time']} 到期，请先核实续费状态。" if expired?
    return "#{@prefix}流量已用尽，请查看流量重置时间或可用套餐。" if exhausted?
    return "#{@prefix}当前显示没有有效套餐，请先在个人中心核实购买记录。" if %w[无 无套餐 未购买 未订阅].include?(@data['plan'])

    nil
  end

  def expired?
    date = @data['expire_time'].to_s
    return false unless date.match?(/\A\d{4}-\d\d-\d\d(?:[T ]\d\d:\d\d(?::\d\d)?(?:Z|[+-]\d\d:\d\d)?)?\z/)

    Date.iso8601(date.first(10)) < Date.current
  rescue Date::Error
    false
  end

  def exhausted?
    @data['traffic_percent'].to_s.match?(/\A100(?:\.0+)?%?\z/) ||
      @data['remaining_traffic'].to_s.match?(/\A0(?:\.0+)?\s*(?:[kmgt]?i?b)?\z/i)
  end
end
