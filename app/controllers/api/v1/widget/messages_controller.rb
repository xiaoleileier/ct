class Api::V1::Widget::MessagesController < Api::V1::Widget::BaseController
  before_action :set_message, only: [:update]

  def index
    @messages = conversation.nil? ? [] : message_finder.perform
  end

  def create
    @contact_inbox.with_lock do
      @contact = @contact_inbox.contact
      set_conversation
      conversation.lock! if inbox.lock_to_single_conversation? || request.headers['X-Widget-Conversation-Id'].present?
      next head :forbidden if reply_blocked?

      key = permitted_params.dig(:message, :echo_id).to_s
      if key.match?(/\A[a-zA-Z0-9_-]{8,64}\z/)
        @message = conversation.messages.incoming.where(sender: @contact).find_by(source_id: "widget:#{key}")
        next if @message
      else
        key = nil
      end
      @message = conversation.messages.new(message_params)
      @message.source_id = "widget:#{key}" if key
      build_attachment
      @message.save!
    end
  end

  def update
    return record_feedback if params.key?(:captain_feedback)

    if @message.content_type == 'input_email'
      @message.update!(submitted_email: contact_email)
      ContactIdentifyAction.new(
        contact: @contact,
        params: { email: contact_email, name: contact_name },
        retain_original_contact_name: true
      ).perform
    else
      @message.update!(message_update_params[:message])
    end
  rescue StandardError => e
    render json: { error: @contact.errors, message: e.message }.to_json, status: :internal_server_error
  end

  private

  def record_feedback
    vote = params.permit(:captain_feedback)[:captain_feedback]
    return head :bad_request unless %w[yes no].include?(vote)

    @message.with_lock do
      attrs = @message.content_attributes
      next head :not_found unless @message.sender_type == 'Captain::Assistant' && @message.outgoing? && !@message.private?
      next head :not_found unless attrs['captain_answer'] && !attrs['deleted']

      @message.update!(content_attributes: attrs.merge('captain_feedback' => vote)) unless attrs['captain_feedback']
    end
    head :no_content unless performed?
  end

  def build_attachment
    return if params[:message][:attachments].blank?

    params[:message][:attachments].each do |uploaded_attachment|
      attachment = @message.attachments.new(
        account_id: @message.account_id,
        file: uploaded_attachment
      )

      attachment.file_type = helpers.file_type(uploaded_attachment&.content_type) if uploaded_attachment.is_a?(ActionDispatch::Http::UploadedFile)
    end
  end

  def set_conversation
    if request.headers['X-Widget-Conversation-Id'].blank? && inbox.lock_to_single_conversation?
      @conversation = single_conversation
    end
    @conversation = create_conversation if conversation.nil?
  end

  def message_finder_params
    {
      filter_internal_messages: true,
      before: permitted_params[:before],
      after: permitted_params[:after]
    }
  end

  def message_finder
    @message_finder ||= MessageFinder.new(conversation, message_finder_params)
  end

  def message_update_params
    params.permit(message: [{ submitted_values: [:name, :title, :value, { csat_survey_response: [:feedback_message, :rating] }] }])
  end

  def permitted_params
    # timestamp parameter is used in create conversation method
    params.permit(:id, :before, :after, :website_token, contact: [:name, :email], message: [:content, :referer_url, :timestamp, :echo_id, :reply_to])
  end

  def set_message
    return head :not_found unless conversation

    @message = conversation.messages.chat.find(permitted_params[:id])
  end
end
