class InvitesController < ApplicationController
  def show
    @group = find_group_by_invite_code
    unless @group
      session.delete(:pending_invite_code)
      return render :show, status: :not_found
    end

    if current_user
      if @group.group_memberships.exists?(user_id: current_user.id)
        session.delete(:pending_invite_code)
        redirect_to @group, notice: "Вы уже состоите в этой группе", status: :see_other
      end
    else
      session[:pending_invite_code] = @group.invite_code
    end
  end

  def create
    @group = find_group_by_invite_code
    unless @group
      session.delete(:pending_invite_code)
      return render :show, status: :not_found
    end

    unless current_user
      session[:pending_invite_code] = @group.invite_code
      return redirect_to login_path, alert: "Войдите или зарегистрируйтесь, чтобы присоединиться к группе", status: :see_other
    end

    @group.add_member!(current_user)
    session.delete(:pending_invite_code)
    redirect_to @group, notice: "Вы присоединились к группе «#{@group.name}»", status: :see_other
  end

  private

  def find_group_by_invite_code
    code = params[:invite_code].to_s.strip
    return nil if code.blank?

    Group.includes(:created_by).find_by(invite_code: code)
  end
end
