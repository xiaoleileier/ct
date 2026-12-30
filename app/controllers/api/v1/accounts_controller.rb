class Api::V1::AccountsController < Api::BaseController
  include AuthHelper

  skip_before_action :authenticate_user!, :set_current_user, :handle_with_exception,
                     only: [:create], raise: false
  before_action :check_signup_enabled, only: [:create]
  before_action :ensure_account_name, only: [:create]
  before_action :validate_captcha, only: [:create]
  before_action :fetch_account, except: [:create]
  before_action :check_authorization, except: [:create]

  rescue_from CustomExceptions::Account::InvalidEmail,
              CustomExceptions::Account::InvalidParams,
              CustomExceptions::Account::UserExists,
              CustomExceptions::Account::UserErrors,
              with: :render_error_response

  def show
    if params[:support_metrics] == '1'
      return head :forbidden unless @current_account_user.administrator?

      days = params[:days].to_i
      days = 1 unless [7, 30].include?(days)
      return render json: Widget::SupportMetrics.dashboard(@account, days: days, questions: params[:questions] == '1')
    end

    @latest_chatwoot_version = ::Redis::Alfred.get(::Redis::Alfred::LATEST_CHATWOOT_VERSION)
    render 'api/v1/accounts/show', format: :json
  end

  def create
    @user, @account = AccountBuilder.new(
      account_name: account_params[:account_name],
      user_full_name: account_params[:user_full_name],
      email: account_params[:email],
      user_password: account_params[:password],
      locale: account_params[:locale],
      user: current_user
    ).perform
    if @user
      send_auth_headers(@user)
      render 'api/v1/accounts/create', format: :json, locals: { resource: @user }
    else
      render_error_response(CustomExceptions::Account::SignupFailed.new({}))
    end
  end

  def cache_keys
    expires_in 10.seconds, public: false, stale_while_revalidate: 5.minutes
    render json: { cache_keys: @account.cache_keys }, status: :ok
  end

  def update
    @account.assign_attributes(account_params.slice(:name, :locale, :domain, :support_email))
    @account.custom_attributes.merge!(custom_attributes_params)
    @account.settings ||= {}
    @account.settings.merge!(settings_params.to_h)
    @account.custom_attributes['onboarding_step'] = 'invite_team' if @account.custom_attributes['onboarding_step'] == 'account_update'
    @account.save!
    broadcast_widget_settings if @account.saved_change_to_settings?
  end

  def update_active_at
    @current_account_user.active_at = Time.now.utc
    @current_account_user.save!
    head :ok
  end

  private

  def broadcast_widget_settings
    before, after = @account.saved_change_to_settings
    keys = %w[widget_hot_questions telegram_group_url telegram_reminder widget_profile_fields]
    return if before.to_h.slice(*keys) == after.to_h.slice(*keys)

    @account.inboxes.where(channel_type: 'Channel::WebWidget').includes(:channel).find_each do |inbox|
      ActionCable.server.broadcast(Widget::InboxSettings.stream(inbox.id), Widget::InboxSettings.event(inbox))
    end
  rescue StandardError => e
    Rails.logger.warn("Widget broadcast failed: #{e.class}")
  end

  def ensure_account_name
    # ensure that account_name and user_full_name is present
    # this is becuase the account builder and the models validations are not triggered
    # this change is to align the behaviour with the v2 accounts controller
    # since these values are not required directly there
    return if account_params[:account_name].present?
    return if account_params[:user_full_name].present?

    raise CustomExceptions::Account::InvalidParams.new({})
  end

  def fetch_account
    @account = current_user.accounts.find(params[:id])
    @current_account_user = @account.account_users.find_by(user_id: current_user.id)
  end

  def account_params
    params.permit(:account_name, :email, :name, :password, :locale, :domain, :support_email, :user_full_name)
  end

  def custom_attributes_params
    params.permit(:industry, :company_size, :timezone)
  end

  def settings_params
    nested = params[:settings].is_a?(ActionController::Parameters) || params[:settings].is_a?(Hash) ? params[:settings] : {}
    merged = params.merge(nested)
    merged.delete(:telegram_relay_bot_token) if merged[:telegram_relay_bot_token].blank?
    validate_relay_bindings(merged[:telegram_relay_bindings]) if merged[:telegram_relay_bindings].present?
    merged.permit(
      :auto_resolve_after, :auto_resolve_message, :auto_resolve_ignore_waiting, :audio_transcriptions, :auto_resolve_label,
      :telegram_support_digest, :telegram_relay_bindings, :telegram_relay_bot_token, :telegram_relay_group_id, :telegram_relay_enabled,
      :widget_hot_questions, :telegram_group_url,
      :widget_load_mode, widget_profile_fields: [],
      telegram_reminder: [:enabled, :on_close, :wait_seconds, :handoff_seconds, :cooldown_hours, :title, :description, :join_label, :stay_label]
    )
  end

  def validate_relay_bindings(value)
    pairs = value.to_s.lines.map(&:strip).reject(&:empty?)
    raise ActionController::BadRequest unless pairs.all? { |line| line.match?(/\A[1-9]\d{0,18}=[1-9]\d{0,17}\z/) }

    bindings = pairs.to_h { |line| line.split('=') }
    ids = bindings.values.map(&:to_i).uniq
    raise ActionController::BadRequest unless bindings.size == pairs.size && @account.users.where(id: ids).count == ids.size
  end

  def check_signup_enabled
    raise ActionController::RoutingError, 'Not Found' if GlobalConfigService.load('ENABLE_ACCOUNT_SIGNUP', 'false') == 'false'
  end

  def validate_captcha
    raise ActionController::InvalidAuthenticityToken, 'Invalid Captcha' unless ChatwootCaptcha.new(params[:h_captcha_client_response]).valid?
  end

  def pundit_user
    {
      user: current_user,
      account: @account,
      account_user: @current_account_user
    }
  end
end
