module Captain::Redaction
  LINK = %r{(?:[a-z][\w+.-]{0,20}://|www\.|[\w.-]{1,253}\.[a-z]{2,24}/)\S+}i
  SECRET = /(?:密码|口令|密钥|验证码|订阅(?:地址|链接)[:：=]|password|passwd|pwd|bearer|api[_ -]?key|token|secret|otp|authorization|verification code|订单号|身份证)["'\s:=：]*(?:是|为|is\s+)?[^\n，。;]+/i
  IDENTIFIER = /[\w.+-]{1,100}[@＠][\w.-]+|(?:\+?\d[ ().-]*){10,}|(?<!\d)\d{6}(?!\d)|\b(?:sk-[\w-]{8,}|[\w-]{24,})\b/i

  def self.clean(value)
    value.to_s.gsub(LINK, '[链接]').gsub(SECRET, '[敏感信息]').gsub(IDENTIFIER, '[隐私]')
  end
end
