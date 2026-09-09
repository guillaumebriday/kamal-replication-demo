class DemoController < ApplicationController
  # The one page of this app. It answers, in order:
  #
  #   1. Which region served this request?             -> APP_REGION
  #   2. Which PostgreSQL is behind each role?         -> Replication.probe
  #   3. Is the standby actually streaming, and how far behind?
  #   4. Does a write land on the primary and show up on the standby?
  def index
    load_snapshot
  end

  # The contents of the self-refreshing Turbo Frame. Polled once a second by
  # app/javascript/application.js, which is what lets you watch a row cross to the
  # standby, and watch the DatabaseSelector flip back from :writing to :reading when
  # the pin expires, without ever reloading the page.
  #
  # It is a GET, so it goes through the DatabaseSelector like any other read.
  def live
    load_snapshot

    render layout: false
  end

  def create
    Ping.create!(message: params[:message].presence || "hello from #{Region.current}")

    flash.now[:notice] = "Written to the primary. Watch it reach the standby below."

    respond_to do |format|
      format.turbo_stream do
        render turbo_stream: [
          turbo_stream.update("ping-form", partial: "demo/form"),
          turbo_stream.update("flash", partial: "shared/flash")
        ]
      end
      format.html { redirect_to root_path, notice: flash.now[:notice] }
    end
  end

  # Deliberately writes during a GET, which is exactly what Devise's `trackable`,
  # counter caches and analytics gems do without telling you.
  #
  # This raises on EVERY GET, not just the ones routed to the standby: the middleware
  # wraps reading requests in `connected_to(prevent_writes: true)` for both roles, so
  # being pinned to the primary does not buy you a write. The fix is to be explicit
  # (`connected_to(role: :writing)`) or, better, to stop writing on reads at all.
  def accidental_write
    Ping.create!(message: "written during a GET")
    redirect_to root_path, notice: "The write went through, which should not happen on a GET."
  rescue ActiveRecord::ReadOnlyError => e
    redirect_to root_path, alert: "ActiveRecord::ReadOnlyError, as it should: #{e.message}"
  end

  private
    def load_snapshot
      @region = Region.current
      @hostname = Region.hostname
      @writing = Replication.probe(:writing)
      @reading = Replication.probe(:reading)
      @followers = Replication.followers
      @pinned_until = pinned_until

      # The role the DatabaseSelector middleware picked for *this* request. It is
      # :reading on a normal GET and :writing while the session is pinned, which is
      # the only visible effect of `delay`.
      @selected_role = ApplicationRecord.current_role

      # Read through whichever role the middleware picked, so the list is literally
      # what the standby has replayed so far.
      @pings = Ping.order(created_at: :desc).limit(15)
    end

    # The DatabaseSelector::Resolver::Session stores the last write as a millisecond
    # timestamp in the session. Reading it back is how the page can tell you *why*
    # it is still talking to the primary right after you submitted the form.
    def pinned_until
      return nil unless (timestamp = session[:last_write])

      Time.at(timestamp / 1000, (timestamp % 1000) * 1000) + Rails.application.config.active_record.database_selector.fetch(:delay)
    end
end
