class Api::V1::Widget::ConversationsController < Api::V1::Widget::BaseController
  include Events::Types

  HISTORY_PAGE_SIZE = 20

  before_action :render_not_found_if_empty, only: [:toggle_typing, :toggle_status, :set_custom_attributes, :destroy_custom_attributes]

  def index
    @conversation = conversation
  end

  def history
    page = [permitted_params[:page].to_i, 1].max
    records = conversations.select(:id, :display_id, :status, :created_at).reorder(last_activity_at: :desc, id: :desc)
                           .offset((page - 1) * HISTORY_PAGE_SIZE).limit(HISTORY_PAGE_SIZE + 1).to_a
    render json: { items: history_items(records.first(HISTORY_PAGE_SIZE)), has_more: records.size > HISTORY_PAGE_SIZE }
  end

  def create
    @contact_inbox.with_lock do
      @contact = @contact_inbox.contact
      key = permitted_params.dig(:message, :echo_id).to_s
      source_id = "widget-create:#{key}" if key.match?(/\A[a-zA-Z0-9_-]{8,64}\z/)
      if source_id
        @conversation = conversations.joins(:messages).find_by(messages: { source_id: source_id })
        next if @conversation
      end

      @conversation = single_conversation
      if @conversation
        @conversation.lock!
        next head :forbidden if reply_blocked?
      else
        process_update_contact
        @conversation = create_conversation
      end
      conversation.messages.create!(message_params.merge(source_id: source_id))
      conversation.reload
    end
  end

  def process_update_contact
    @contact = ContactIdentifyAction.new(
      contact: @contact,
      params: { email: contact_email, phone_number: contact_phone_number, name: contact_name },
      retain_original_contact_name: true,
      discard_invalid_attrs: true
    ).perform
  end

  def update_last_seen
    head :ok && return if conversation.nil?

    conversation.contact_last_seen_at = DateTime.now.utc
    conversation.save!
    ::Conversations::UpdateMessageStatusJob.perform_later(conversation.id, conversation.contact_last_seen_at)
    head :ok
  end

  def transcript
    if conversation.present? && conversation.contact.present? && conversation.contact.email.present?
      ConversationReplyMailer.with(account: conversation.account).conversation_transcript(
        conversation,
        conversation.contact.email
      )&.deliver_later
    end
    head :ok
  end

  def toggle_typing
    case permitted_params[:typing_status]
    when 'on'
      trigger_typing_event(CONVERSATION_TYPING_ON, permitted_params[:typing_text])
    when 'off'
      trigger_typing_event(CONVERSATION_TYPING_OFF)
    end

    head :ok
  end

  def toggle_status
    return head :forbidden unless @web_widget.end_conversation?

    unless conversation.resolved?
      conversation.status = :resolved
      conversation.save!
    end
    head :ok
  end

  def set_custom_attributes
    conversation.update!(custom_attributes: permitted_params[:custom_attributes])
  end

  def destroy_custom_attributes
    conversation.custom_attributes = conversation.custom_attributes.excluding(params[:custom_attribute])
    conversation.save!
    render json: conversation
  end

  private

  def history_items(records)
    messages = Message.chat.where(conversation_id: records.map(&:id)).where("messages.content_attributes ->> 'deleted' IS DISTINCT FROM 'true'")
    previews = messages.reorder(:conversation_id, created_at: :desc, id: :desc)
                       .select('DISTINCT ON (conversation_id) conversation_id, content, created_at').index_by(&:conversation_id)
    unread = messages.outgoing.joins(:conversation).reorder(nil)
                     .where('conversations.contact_last_seen_at IS NULL OR messages.created_at > conversations.contact_last_seen_at')
                     .group(:conversation_id).count
    records.map do |record|
      message = previews[record.id]
      { id: record.display_id, status: record.status, preview: message&.content.to_s.truncate(100),
        updated_at: (message&.created_at || record.created_at).to_i, unread_count: unread.fetch(record.id, 0) }
    end
  end

  def trigger_typing_event(event, typing_text = nil)
    Rails.configuration.dispatcher.dispatch(
      event,
      Time.zone.now,
      conversation: conversation,
      user: @contact,
      typing_text: typing_text
    )
  end

  def render_not_found_if_empty
    return head :not_found if conversation.nil?
  end

  def permitted_params
    params.permit(:id, :page, :typing_status, :typing_text, :website_token, :email, contact: [:name, :email, :phone_number],
                                                                             message: [:content, :referer_url, :timestamp, :echo_id],
                                                                             custom_attributes: {})
  end
end
