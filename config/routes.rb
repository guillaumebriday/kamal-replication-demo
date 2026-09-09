Rails.application.routes.draw do
  root "demo#index"

  get  "live" => "demo#live", as: :live
  post "pings" => "demo#create", as: :pings
  get  "accidental-write" => "demo#accidental_write", as: :accidental_write

  # Liveness only: does the app boot? This is what kamal-proxy polls during a deploy.
  get "up" => "rails/health#show", as: :rails_health_check

  # Readiness, including replication lag. This is what a geo load balancer should poll.
  get "health" => "health#show", as: :health
end
