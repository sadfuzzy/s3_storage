class ApplicationController < ActionController::API
  before_action :authenticate!

  private

  def authenticate!
    token = request.headers['Authorization'].to_s.delete_prefix('Bearer ').strip
    return if token.present? &&
              ActiveSupport::SecurityUtils.secure_compare(token, ENV.fetch('API_TOKEN'))
    render json: { error: 'Unauthorized' }, status: :unauthorized
  end
end
