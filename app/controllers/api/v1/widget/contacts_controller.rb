class Api::V1::Widget::ContactsController < Api::V1::Widget::BaseController
  include WidgetHelper

  before_action :validate_hmac, only: [:set_user]

  def show
    @profile = {}
    return unless @contact_inbox.hmac_verified?

    fields = Array(@current_account.settings&.dig('widget_profile_fields'))
    return if fields.empty?

    if (fields & Widget::AccountSnapshot::FIELDS).any?
      @profile = Widget::AccountSnapshot.new(@contact_inbox).fetch(force: params[:refresh] == '1').slice(*fields, 'last_sync_at', 'stale')
    end
    if fields.include?('masked_email') && @contact.email.to_s.match?(URI::MailTo::EMAIL_REGEXP)
      @profile['masked_email'] = @contact.email.sub(/\A[^@]+/, '***')
    end
  end

  def update
    identify_contact(@contact)
  end

  def set_user
    contact = nil

    if a_different_contact?
      @contact_inbox, @widget_auth_token = build_contact_inbox_with_token(@web_widget)
      contact = @contact_inbox.contact
    else
      contact = @contact
    end

    ActiveRecord::Base.transaction do
      identify_contact(contact)
      @contact_inbox.update!(hmac_verified: true) if should_verify_hmac? && valid_hmac?
    end
  end

  # TODO : clean up this with proper routes delete contacts/custom_attributes
  def destroy_custom_attributes
    @contact.custom_attributes = @contact.custom_attributes.excluding(params[:custom_attributes])
    @contact.save!
    head :no_content
  end

  private

  def identify_contact(contact)
    contact_identify_action = ContactIdentifyAction.new(
      contact: contact,
      params: identity_params,
      discard_invalid_attrs: true
    )
    @contact = contact_identify_action.perform
    @contact_inbox.reload
  end

  def identity_params
    attributes = permitted_params.to_h.deep_symbolize_keys
    attributes.delete(:identifier) unless action_name == 'set_user' && should_verify_hmac?
    attributes[:identifier] = attributes[:identifier].to_s if attributes.key?(:identifier)
    attributes
  end

  def a_different_contact?
    email = permitted_params[:email].to_s.downcase
    return @contact.email.present? && @contact.email != email if !should_verify_hmac? && @contact.identifier.blank? && email.present?

    @contact.identifier.present? && (!should_verify_hmac? || @contact.identifier != permitted_params[:identifier].to_s)
  end

  def validate_hmac
    identifier = permitted_params[:identifier]
    return head :unprocessable_entity unless (identifier.is_a?(String) || identifier.is_a?(Integer)) && identifier.present?
    return unless should_verify_hmac?

    render json: { error: 'HMAC failed: Invalid Identifier Hash Provided' }, status: :unauthorized unless valid_hmac?
  end

  def should_verify_hmac?
    @web_widget.hmac_mandatory || params[:identifier_hash].present?
  end

  def valid_hmac?
    expected = OpenSSL::HMAC.hexdigest(
      'sha256',
      @web_widget.hmac_token,
      params[:identifier].to_s
    )
    ActiveSupport::SecurityUtils.secure_compare(expected, params[:identifier_hash].to_s)
  end

  def permitted_params
    params.permit(:website_token, :identifier, :identifier_hash, :email, :name, :avatar_url, :phone_number, custom_attributes: {},
                                                                                                            additional_attributes: {})
  end
end
