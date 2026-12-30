require 'agents'

# ai-agents 0.4.3 exposes streaming on Chat#complete but not AgentRunner#run.
# Extend only this request's chat objects, including scenario handoffs.
class Captain::Assistant::StreamingRunner < Agents::Runner
  module StreamChat
    attr_accessor :reply_stream

    def complete(&)
      reply_stream.reset
      super { |chunk| reply_stream.append(chunk.content) }
    end
  end

  def initialize(stream)
    @stream = stream
  end

  def execute(agents, input, context)
    registry = agents.index_by(&:name)
    previous = context[:conversation_history].reverse.find { |item| item[:role] == :assistant && item[:agent_name] }
    agent = registry[previous&.dig(:agent_name)] || agents.first
    result = run(agent, input, context: context, registry: registry, max_turns: 12)
    return result if result.error.present? || result.context&.dig(:state, :handoff_requested)

    throw :captain_invalid unless result.output.is_a?(Hash) && result.output['response'].is_a?(String)

    result
  end

  private

  def create_chat(agent, context)
    chat = super
    chat.extend(StreamChat)
    chat.reply_stream = @stream
    chat
  end
end
