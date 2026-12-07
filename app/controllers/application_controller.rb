class ApplicationController < ActionController::Base
  # Only allow modern browsers supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has.
  allow_browser versions: :modern

  helper_method :current_user, :pending_invite_group

  private

  def current_user
    return @current_user if defined?(@current_user)

    @current_user = User.find_by(id: session[:user_id]) if session[:user_id]
  end

  def pending_invite_group
    return @pending_invite_group if defined?(@pending_invite_group)

    code = session[:pending_invite_code].to_s.strip
    @pending_invite_group = code.present? ? Group.find_by(invite_code: code) : nil
  end

  def require_user
    redirect_to login_path, alert: "Войдите, чтобы продолжить" unless current_user
  end

  def redirect_signed_in_user
    redirect_to root_path if current_user
  end

  def start_session(user)
    reset_session
    session[:user_id] = user.id
  end

  def complete_sign_in(user)
    pending_code = session[:pending_invite_code].to_s.strip
    start_session(user)

    if pending_code.present? && (group = Group.find_by(invite_code: pending_code))
      group.add_member!(user)
      return redirect_to group, notice: "Вы присоединились к группе «#{group.name}»", status: :see_other
    end

    redirect_to root_path, status: :see_other
  end
end
