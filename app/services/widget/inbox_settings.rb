# Only visitor-visible fields belong in this payload. Never broadcast contact or session details.
class Widget::InboxSettings
  REMINDER_FIELDS = %w[enabled on_close wait_seconds handoff_seconds cooldown_hours title description join_label stay_label].freeze

  def self.stream(inbox_id)
    "widget_settings:#{inbox_id}"
  end

  def self.event(inbox)
    { event: 'widget.settings_changed', data: new(inbox).as_json }
  end

  def initialize(inbox)
    @inbox = inbox
    @channel = inbox.channel
  end

  def as_json(*)
    settings = @inbox.account.settings || {}
    {
      hotQuestions: @inbox.account.custom_hot_questions,
      telegramGroupUrl: settings['telegram_group_url'],
      telegramReminder: settings['telegram_reminder']&.slice(*REMINDER_FIELDS),
      widgetProfileFields: Array(settings['widget_profile_fields']) & (Widget::AccountSnapshot::FIELDS + ['masked_email']),
      hasAConnectedAgentBot: @inbox.agent_bot.present?,
      avatarUrl: @inbox.avatar_url, websiteName: @inbox.name,
      welcomeTitle: @channel.welcome_title.to_s, welcomeTagline: @channel.welcome_tagline.to_s,
      widgetColor: @channel.widget_color, replyTime: @channel.reply_time,
      lockToSingleConversation: @inbox.lock_to_single_conversation,
      allowMessagesAfterResolved: @inbox.allow_messages_after_resolved,
      enabledFeatures: @channel.selected_feature_flags,
      preChatFormEnabled: @channel.pre_chat_form_enabled, preChatFormOptions: @channel.pre_chat_form_options,
      csatSurveyEnabled: @inbox.csat_survey_enabled, outOfOfficeMessage: @inbox.out_of_office_message,
      workingHoursEnabled: @inbox.working_hours_enabled, workingHours: @inbox.working_hours,
      timezone: @inbox.timezone, utcOffset: ActiveSupport::TimeZone[@inbox.timezone].now.formatted_offset,
      portal: portal_settings
    }
  end

  private

  def portal_settings
    portal = @inbox.portal
    return unless portal

    { slug: portal.slug, config: portal.config&.slice('allowed_locales') }
  end
end
