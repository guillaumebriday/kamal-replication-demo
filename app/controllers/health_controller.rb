# The endpoint your geo load balancer polls, as opposed to `/up`.
#
# A region whose standby is ten minutes behind boots fine and answers `/up` with a
# 200 while serving stale data to everyone routed to it. This one fails instead, so
# the load balancer takes the region out of rotation.
#
# Keep `proxy.healthcheck.path` on `/up`: pointing Kamal at this one would make a
# lagging replica fail your deploys, which is not what you want at all.
class HealthController < ApplicationController
  MAX_LAG = 30.seconds

  def show
    lag = Replication.reading_lag

    if lag > MAX_LAG
      render plain: "replication lag: #{lag}s", status: :service_unavailable
    else
      render plain: "ok (region=#{Region.current}, lag=#{lag.round(3)}s)"
    end
  rescue StandardError => e
    render plain: "replica unreachable: #{e.message}", status: :service_unavailable
  end
end
