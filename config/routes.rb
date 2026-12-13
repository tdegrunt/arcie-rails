Arcie::Rails::Engine.routes.draw do
  root to: "imports#index"

  resources :imports, except: [:edit] do
    member do
      post :dry_run
      post :perform
      post :retry_failed
      post :stop
      get :progress
    end
  end

  resources :exports, only: [:index, :new, :create, :show, :destroy] do
    member do
      get :progress
    end
  end
end
