Rails.application.routes.draw do
  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  get "up" => "rails/health#show", as: :rails_health_check

  root "groups#index"
  get "register", to: "registrations#new"
  post "register", to: "registrations#create"
  get "login", to: "sessions#new"
  post "login", to: "sessions#create"
  delete "logout", to: "sessions#destroy"

  get "join/:invite_code", to: "invites#show", as: :group_invite
  post "join/:invite_code", to: "invites#create"

  resources :groups, only: [:index, :show, :new, :create, :edit, :update] do
    post :join, on: :collection
    post :regenerate_invite, on: :member
    post :add_known_members, on: :member
    get :balances, on: :member
    get :analytics, on: :member
    resources :expenses
    resources :settlements, only: [:index, :new, :create, :edit, :update, :destroy] do
      get :history, on: :collection
    end
  end
end
