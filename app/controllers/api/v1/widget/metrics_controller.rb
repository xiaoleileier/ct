class Api::V1::Widget::MetricsController < ApplicationController
  include WebsiteTokenHelper
  before_action :set_web_widget

  def create
    event = params[:event]
    return head :bad_request unless %w[loaded sdk_load_failed timeout disconnected reconnected api_timeout].include?(event)

    Widget::SupportMetrics.record(@web_widget.inbox.id, event)
    head :no_content
  end
end
