# The SDK has a stable public URL, unlike fingerprinted application assets.
class WidgetSdkCache
  def initialize(app)
    @app = app
  end

  def call(env)
    return @app.call(env) unless env['PATH_INFO'] == '/packs/js/sdk.js'

    status, headers, body = @app.call(env)
    if [200, 206, 304].include?(status)
      headers.delete('Cache-Control')
      # Legacy snippets never rotate their URL. Keep browser and shared cache lifetimes short.
      ttl = env['QUERY_STRING'].to_s.match?(/(?:\A|&)v=\d+(?:&|\z)/) ? 300 : 60
      headers['cache-control'] = "public, max-age=#{ttl}, must-revalidate"
    end
    [status, headers, body]
  end
end
