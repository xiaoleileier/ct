require 'agents'

class Captain::Assistant::AgentRunnerService
  CONVERSATION_STATE_ATTRIBUTES = %i[
    id display_id inbox_id contact_id status priority
    label_list custom_attributes additional_attributes
  ].freeze

  CONTACT_STATE_ATTRIBUTES = %i[
    id name email phone_number identifier contact_type
    custom_attributes additional_attributes
  ].freeze

  def initialize(assistant:, conversation: nil, callbacks: {})
    @assistant = assistant
    @conversation = conversation
    @callbacks = callbacks
  end

  def generate_response(message_history: [], customer_profile: nil)
    @customer_profile = customer_profile
    message_to_process = extract_last_user_message(message_history)
    history = message_history.last&.dig(:role) == 'user' ? message_history[0...-1] : message_history
    context = build_context(history)

    Llm::OpenAiFailover.with_provider(default_model: OpenAiConstants::DEFAULT_MODEL) do |provider|
      apply_agents_config(provider)
      agents = build_and_wire_agents(model: provider[:model])
      result = run_agents(agents, message_to_process, context)
      raise StandardError, result.error.to_s if result.respond_to?(:error) && result.error.present?

      if @conversation && result.respond_to?(:usage) && result.usage.respond_to?(:total_tokens)
        usage = result.usage
        Widget::SupportMetrics.usage(@conversation.inbox_id, provider[:model], usage.try(:input_tokens),
                                     usage.try(:output_tokens), usage.total_tokens)
      end
      next { 'response' => 'conversation_handoff' } if result.context&.dig(:state, :handoff_requested)

      process_agent_result(result)
    end
  rescue StandardError => e
    # when running the agent runner service in a rake task, the conversation might not have an account associated
    # for regular production usage, it will run just fine
    ChatwootExceptionTracker.new(e, account: @conversation&.account).capture_exception
    Rails.logger.error "[Captain V2] AgentRunnerService error: #{e.class}"
    Rails.logger.error e.backtrace.join("\n")

    error_response(e.message)
  end

  private

  def run_agents(agents, input, context)
    stream = @callbacks[:reply_stream]
    return Captain::Assistant::StreamingRunner.new(stream).execute(agents, input, context) if stream

    runner = Agents::Runner.with_agents(*agents)
    runner = add_callbacks_to_runner(runner) if @callbacks.any?
    runner.run(input, context: context, max_turns: 12)
  end

  def apply_agents_config(provider)
    Agents.configure do |config|
      config.openai_api_key = provider[:api_key]
      config.openai_api_base = provider[:uri_base]
      config.default_model = provider[:model]
      config.debug = false
    end
  rescue StandardError => e
    Rails.logger.error "Failed to refresh AI Agents SDK config: #{e.message}"
  end

  def build_context(message_history)
    conversation_history = message_history.map do |msg|
      content = extract_text_from_content(msg[:content])

      {
        role: msg[:role].to_sym,
        content: content,
        agent_name: msg[:agent_name]
      }
    end

    {
      conversation_history: conversation_history,
      state: build_state
    }
  end

  def extract_last_user_message(message_history)
    last_user_msg = message_history.reverse.find { |msg| msg[:role] == 'user' }

    extract_text_from_content(last_user_msg[:content])
  end

  def extract_text_from_content(content)
    # Handle structured output from agents
    return content[:response] || content['response'] || content.to_s if content.is_a?(Hash)

    return content unless content.is_a?(Array)

    text_parts = content.select { |part| part[:type] == 'text' }.pluck(:text)
    text_parts.join(' ')
  end

  # Response formatting methods
  def process_agent_result(result)
    response = format_response(result.output)

    # Extract agent name from context
    response['agent_name'] = result.context&.dig(:current_agent)

    response
  end

  def format_response(output)
    if output.is_a?(Hash)
      res = output['response'] || output[:response] || output['result'] || output[:result] || output['content'] || output[:content] || output.to_s
      return { 'response' => res, 'content' => res, 'reasoning' => output['reasoning'] || output[:reasoning] }.with_indifferent_access
    end

    clean_str = output.to_s.strip
    clean_str = clean_str.gsub(/\A```(?:json)?\s*/i, '').gsub(/\s*```\z/, '').strip

    begin
      parsed = JSON.parse(clean_str)
      if parsed.is_a?(Hash)
        res = parsed['response'] || parsed['result'] || parsed['content'] || clean_str
        return { 'response' => res, 'content' => res, 'reasoning' => parsed['reasoning'] }.with_indifferent_access
      end
    rescue JSON::ParserError
      if clean_str =~ /"response"\s*:\s*"((?:[^"\\]|\\.)*)"/m
        res = $1.gsub(/\\"/, '"').gsub(/\\n/, "\n").gsub(/\\\\/, '\\')
        return { 'response' => res, 'content' => res }.with_indifferent_access
      end
    end

    {
      'response' => clean_str,
      'content' => clean_str,
      'reasoning' => 'Processed by agent'
    }.with_indifferent_access
  end

  def error_response(error_message)
    {
      'response' => 'conversation_handoff',
      'reasoning' => "Error occurred: #{error_message}"
    }
  end

  def build_state
    state = {
      account_id: @assistant.account_id,
      assistant_id: @assistant.id,
      assistant_config: @assistant.config
    }

    if @conversation
      state[:conversation] = @conversation.attributes.symbolize_keys.slice(*CONVERSATION_STATE_ATTRIBUTES)
      if @conversation.contact
        state[:contact] = @conversation.contact.attributes.symbolize_keys.slice(*CONTACT_STATE_ATTRIBUTES)
        state[:customer_profile] = @customer_profile || Captain::Conversation::ReplyPolicy.new(@conversation).profile
      end
    end

    state
  end

  def build_and_wire_agents(model: nil)
    assistant_agent = @assistant.agent(model: model)
    scenario_agents = @assistant.scenarios.enabled.map { |scenario| scenario.agent(model: model) }

    assistant_agent.register_handoffs(*scenario_agents) if scenario_agents.any?
    scenario_agents.each { |scenario_agent| scenario_agent.register_handoffs(assistant_agent) }

    [assistant_agent] + scenario_agents
  end

  def add_callbacks_to_runner(runner)
    runner = add_agent_thinking_callback(runner) if @callbacks[:on_agent_thinking]
    runner = add_tool_start_callback(runner) if @callbacks[:on_tool_start]
    runner = add_tool_complete_callback(runner) if @callbacks[:on_tool_complete]
    runner = add_agent_handoff_callback(runner) if @callbacks[:on_agent_handoff]
    runner
  end

  def add_agent_thinking_callback(runner)
    runner.on_agent_thinking do |*args|
      @callbacks[:on_agent_thinking].call(*args)
    rescue StandardError => e
      Rails.logger.warn "[Captain] Callback error for agent_thinking: #{e.message}"
    end
  end

  def add_tool_start_callback(runner)
    runner.on_tool_start do |*args|
      @callbacks[:on_tool_start].call(*args)
    rescue StandardError => e
      Rails.logger.warn "[Captain] Callback error for tool_start: #{e.message}"
    end
  end

  def add_tool_complete_callback(runner)
    runner.on_tool_complete do |*args|
      @callbacks[:on_tool_complete].call(*args)
    rescue StandardError => e
      Rails.logger.warn "[Captain] Callback error for tool_complete: #{e.message}"
    end
  end

  def add_agent_handoff_callback(runner)
    runner.on_agent_handoff do |*args|
      @callbacks[:on_agent_handoff].call(*args)
    rescue StandardError => e
      Rails.logger.warn "[Captain] Callback error for agent_handoff: #{e.message}"
    end
  end
end
