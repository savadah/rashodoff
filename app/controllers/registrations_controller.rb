class RegistrationsController < ApplicationController
  before_action :redirect_signed_in_user

  def new
    @user = User.new
  end

  def create
    attributes = params.expect(user: [:name, :first_name, :last_name, :email, :password, :password_confirmation])
    @user = User.new(email: attributes[:email])

    if attributes.key?(:first_name) || attributes.key?(:last_name)
      @user.require_full_name = true
      @user.first_name = attributes[:first_name]
      @user.last_name = attributes[:last_name]
    else
      @user.name = attributes[:name]
    end

    @user.password = attributes[:password].to_s
    @user.password_confirmation = attributes[:password_confirmation].to_s

    if @user.save
      complete_sign_in(@user)
    else
      render :new, status: :unprocessable_content
    end
  rescue ActiveRecord::RecordNotUnique
    @user.errors.add(:email, :taken)
    render :new, status: :unprocessable_content
  end
end
