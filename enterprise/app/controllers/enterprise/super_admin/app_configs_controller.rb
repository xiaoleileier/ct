module Enterprise::SuperAdmin::AppConfigsController
  LEGACY_BACKUP_KEYS = %w[
    CAPTAIN_OPEN_AI_BACKUP_API_KEY
    CAPTAIN_OPEN_AI_BACKUP_MODEL
    CAPTAIN_OPEN_AI_BACKUP_ENDPOINT
  ].freeze

  def show
    super
    preload_captain_backup_providers if @config == 'captain'
  end

  def create
    sanitize_captain_backup_providers if @config == 'captain'
    super
    return unless @config == 'captain'

    clear_legacy_captain_backup_configs
    Llm::OpenAiFailover.reset_primary_status!
  end

  private

  def preload_captain_backup_providers
    return if @app_config.key?('CAPTAIN_OPEN_AI_BACKUP_PROVIDERS')

    @app_config['CAPTAIN_OPEN_AI_BACKUP_PROVIDERS'] = Llm::OpenAiFailover.raw_backup_providers.to_json
  end

  def sanitize_captain_backup_providers
    raw = params.dig('app_config', 'CAPTAIN_OPEN_AI_BACKUP_PROVIDERS')
    return if raw.nil?

    cleaned = Llm::OpenAiFailover.parse_backup_providers(raw)
    params['app_config']['CAPTAIN_OPEN_AI_BACKUP_PROVIDERS'] = cleaned.to_json
  end

  def clear_legacy_captain_backup_configs
    InstallationConfig.where(name: LEGACY_BACKUP_KEYS).delete_all
  end

  def allowed_configs
    return super if ChatwootHub.pricing_plan == 'community'

    case @config
    when 'custom_branding'
      @allowed_configs = custom_branding_options
    when 'internal'
      @allowed_configs = internal_config_options
    when 'captain'
      @allowed_configs = captain_config_options
    else
      super
    end
  end

  def custom_branding_options
    %w[
      LOGO_THUMBNAIL
      LOGO
      LOGO_DARK
      BRAND_NAME
      INSTALLATION_NAME
      BRAND_URL
      WIDGET_BRAND_URL
      TERMS_URL
      PRIVACY_URL
      DISPLAY_MANIFEST
    ]
  end

  def internal_config_options
    %w[CHATWOOT_INBOX_TOKEN CHATWOOT_INBOX_HMAC_KEY ANALYTICS_TOKEN CLEARBIT_API_KEY DASHBOARD_SCRIPTS INACTIVE_WHATSAPP_NUMBERS BLOCKED_EMAIL_DOMAINS
       SKIP_INCOMING_BCC_PROCESSING CAPTAIN_CLOUD_PLAN_LIMITS ACCOUNT_SECURITY_NOTIFICATION_WEBHOOK_URL CHATWOOT_INSTANCE_ADMIN_EMAIL
       OG_IMAGE_CDN_URL OG_IMAGE_CLIENT_REF CLOUDFLARE_API_KEY CLOUDFLARE_ZONE_ID]
  end

  def captain_config_options
    %w[
      CAPTAIN_OPEN_AI_API_KEY
      CAPTAIN_OPEN_AI_MODEL
      CAPTAIN_OPEN_AI_ENDPOINT
      CAPTAIN_OPEN_AI_BACKUP_PROVIDERS
      CAPTAIN_EMBEDDING_MODEL
      CAPTAIN_FIRECRAWL_API_KEY
    ]
  end
end
