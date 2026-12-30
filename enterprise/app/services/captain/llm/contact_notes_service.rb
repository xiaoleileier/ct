class Captain::Llm::ContactNotesService < Llm::BaseOpenAiService
  def initialize(assistant, conversation)
    super()
    @assistant = assistant
    @conversation = conversation
    @contact = conversation.contact
    rows = conversation.messages.where(private: false, message_type: [:incoming, :outgoing])
                       .where("content_attributes ->> 'deleted' IS DISTINCT FROM 'true'").reorder(id: :desc).limit(40).pluck(:message_type, :content)
    @content = rows.reverse.map { |role, text| "#{role}: #{Captain::Redaction.clean(text).truncate(1000)}" }.join("\n")
  end

  def generate_and_update_notes
    generate_notes.each do |note|
      @contact.notes.create!(content: Captain::Redaction.clean(note))
    end
  end

  private

  attr_reader :content

  def generate_notes
    response = @client.chat(parameters: chat_parameters)
    parse_response(response)
  rescue OpenAI::Error => e
    Rails.logger.error "OpenAI API Error: #{e.class}"
    []
  end

  def chat_parameters
    account_language = @conversation.account.locale_english_name
    prompt = Captain::Llm::SystemPromptsService.notes_generator(account_language)

    {
      model: @model,
      response_format: { type: 'json_object' },
      messages: [
        {
          role: 'system',
          content: prompt
        },
        {
          role: 'user',
          content: content
        }
      ]
    }
  end

  def parse_response(response)
    content = response.dig('choices', 0, 'message', 'content')
    return [] if content.nil?

    clean_str = content.to_s.gsub(/\A```(?:json)?\s*/i, '').gsub(/\s*```\z/, '').strip
    JSON.parse(clean_str).fetch('notes', [])
  rescue JSON::ParserError => e
    Rails.logger.error "Error in parsing GPT processed response: #{e.class}"
    []
  end
end
