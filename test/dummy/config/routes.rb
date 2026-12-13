Rails.application.routes.draw do
  mount Arcie::Rails::Engine => "/arcie"
  mount Mensa::Engine => "/mensa"
  root to: redirect("/arcie")
end
