# One accumulator per provider attempt and tool round.
class Captain::Llm::StreamCompletion
  def initialize(stream)
    @stream = stream
    @stream.reset
    @text = +''
    @calls = {}
  end

  def run(client, params)
    options = { stream: method(:receive).to_proc, stream_options: { include_usage: true }, response_format: { type: 'json_object' } }
    result = client.chat(parameters: params.merge(options))
    return result if result.is_a?(Hash) && result['error']

    message = if @finish == 'tool_calls' && @calls.any?
                throw :captain_invalid unless @calls.values.all? { |call| call.dig('function', 'name') == 'search_documentation' }

                { 'tool_calls' => @calls.values }
              elsif @finish == 'stop' && @calls.empty?
                answer = JSON.parse(@text).fetch('response')
                throw :captain_invalid unless answer.is_a?(String)

                { 'content' => @text }
              else
                throw :captain_invalid
              end
    { 'choices' => [{ 'message' => message }], 'usage' => @usage, 'model' => @model }
  end

  private

  def receive(chunk, *)
    throw :captain_invalid if chunk['error']

    @usage ||= chunk['usage']
    @model ||= chunk['model']
    choice = chunk.dig('choices', 0) || {}
    @finish ||= choice['finish_reason']
    delta = choice['delta'] || {}
    Array(delta['tool_calls']).each { |part| merge_tool(part) }
    @text << delta['content'].to_s
    @stream.append(delta['content'])
  end

  def merge_tool(part)
    call = @calls[part.fetch('index')] ||= { 'type' => 'function', 'function' => { 'name' => +'', 'arguments' => +'' } }
    call['id'] ||= part['id']
    call['function'].each_key { |key| call['function'][key] << part.dig('function', key).to_s }
  end
end
