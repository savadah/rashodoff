class SessionsController < ApplicationController
  before_action :redirect_signed_in_user, only: [:new, :create]
  before_action :require_user, only: :destroy

  def new
  end

  def create
    credentials = params.expect(session: [:email, :password])
    @email = credentials[:email]
    password = credentials[:password].to_s
    if password.bytesize <= ActiveModel::SecurePassword::MAX_PASSWORD_LENGTH_ALLOWED
      user = User.authenticate_by(email: @email.to_s, password: password)
    end

    if user
      complete_sign_in(user)
    else
      flash.now[:alert] = "Неверный email или пароль"
      render :new, status: :unprocessable_content
    end
  end

  def destroy
    reset_session
    redirect_to login_path, notice: "Вы вышли из аккаунта", status: :see_other
  end
end
