# Per-request evidence shared by both Captain tool implementations.
class Captain::Conversation::ReplyEvidence
  attr_reader :sources

  QUANTITY = /\d{4}[-年\/]\d{1,2}[-月\/]\d{1,2}|\d+(?:\.\d+)?\s*(?:[kmgt]i?b|元|台设备|%|天后)/i
  ACCOUNT_CLAIM = /(?:你的|您的|您当前的|当前账户|您已).{0,12}(?:已到期|已过期|已耗尽|已用完|已封禁|已停用|无套餐|没有套餐|已支付|已到账)/

  def capture(responses)
    responses.each { |response| sources[response.id] = response.answer }
  end

  def initialize(text, profile)
    @sources = {}
    @requires_docs = text.match?(Captain::Conversation::AccountDiagnosis::CONNECTION) || text.match?(/续费|续订|怎么购买/)
    @data = profile[:source] == 'stale server cache' ? {} : profile[:custom_attributes].to_h
  end

  def supported?(text)
    return false if @requires_docs && sources.empty?
    return false if text.match?(ACCOUNT_CLAIM)

    quantities = text.scan(QUANTITY)
    return true if quantities.empty?

    facts = (@data.values + sources.values).join("\n").downcase.delete(' ').scan(QUANTITY)
    quantities.all? { |quantity| facts.include?(quantity.downcase.delete(' ')) }
  end

  def exact_source(text)
    sources.key(text)
  end
end
