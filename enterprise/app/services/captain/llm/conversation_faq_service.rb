class Captain::Llm::ConversationFaqService < Llm::BaseOpenAiService
  DISTANCE_THRESHOLD = 0.3

  def initialize(assistant, conversation)
    super()
    @assistant = assistant
    @conversation = conversation
    @sample = Captain::Conversation::LearningSample.new(conversation)
    @content = @sample.transcript
  end

  # Generates and deduplicates FAQs from conversation content
  # Skips processing if there was no human interaction
  def generate_and_deduplicate
    return [] if content.blank?

    new_faqs = Array(generate).select do |faq|
      faq.is_a?(Hash) && @sample.safe?(faq['question']) && @sample.safe?(faq['answer']) &&
        faq['question'].size <= 200 && faq['answer'].size <= 1200
    end.uniq { |faq| faq['question'] }.first(3)
    return [] if new_faqs.empty?

    duplicate_faqs, unique_faqs = find_and_separate_duplicates(new_faqs)
    log_duplicate_faqs(duplicate_faqs) if Rails.env.development?
    save_new_faqs(unique_faqs)
  end

  private

  attr_reader :content, :conversation, :assistant

  def find_and_separate_duplicates(faqs)
    duplicate_faqs = []
    unique_faqs = []

    faqs.each do |faq|
      combined_text = "#{faq['question']}: #{faq['answer']}"
      embedding = Captain::Llm::EmbeddingService.new.get_embedding(combined_text)
      similar_faqs = find_similar_faqs(embedding)

      correction = @sample.correction? && similar_faqs.all?(&:approved?)
      if assistant.responses.exists?(question: faq['question'], answer: faq['answer']) || (similar_faqs.any? && !correction)
        duplicate_faqs << { faq: faq, similar_faqs: similar_faqs }
      else
        unique_faqs << faq
      end
    end

    [duplicate_faqs, unique_faqs]
  end

  def find_similar_faqs(embedding)
    return [] if embedding.blank?

    similar_faqs = assistant
                   .responses
                   .nearest_neighbors(:embedding, embedding, distance: 'cosine').limit(5)
    similar_faqs.select { |record| record.neighbor_distance < DISTANCE_THRESHOLD }
  rescue StandardError => e
    Rails.logger.warn "[ConversationFaqService] find_similar_faqs error: #{e.class}"
    []
  end

  def save_new_faqs(faqs)
    return [] unless conversation.reload.resolved? && conversation.inbox.captain_assistant == assistant
    return [] unless Captain::Conversation::LearningSample.new(conversation).transcript == content

    faqs.map do |faq|
      assistant.responses.find_or_create_by!(
        question: faq['question'],
        answer: faq['answer'],
        status: 'pending',
        documentable: conversation
      )
    end
  end

  def log_duplicate_faqs(duplicate_faqs)
    return if duplicate_faqs.empty?

    Rails.logger.info "Found #{duplicate_faqs.length} duplicate FAQs:"
  end

  def generate
    response = @client.chat(parameters: chat_parameters)
    parse_response(response)
  rescue OpenAI::Error => e
    Rails.logger.error "Captain FAQ generation failed: #{e.class}"
    []
  end

  def chat_parameters
    account_language = @conversation.account.locale_english_name
    prompt = Captain::Llm::SystemPromptsService.conversation_faq_generator(account_language)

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
    parsed = JSON.parse(clean_str)
    parsed.is_a?(Hash) ? parsed.fetch('faqs', []) : []
  rescue JSON::ParserError => e
    Rails.logger.error "Invalid FAQ response: #{e.class}"
    []
  end
end
