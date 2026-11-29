# Everything the demo pages know about the PostgreSQL behind a given Active Record role.
#
# The point of the whole project is that `Replication.probe(:writing)` and
# `Replication.probe(:reading)` come back describing two different machines.
module Replication
  Probe = Data.define(:role, :endpoint, :server, :port, :database, :in_recovery, :lag_seconds, :error) do
    def standby? = in_recovery

    def label = standby? ? "standby (read-only)" : "primary (read-write)"

    # Prefer the host and port from the role's DATABASE_*_URL. `inet_server_addr()` is
    # the address PostgreSQL sees itself on, which behind Docker is the container's IP
    # on the host's own bridge network: the same 172.18.0.2 on both machines.
    def address = endpoint || [ server, port ].compact.join(":").presence || "local socket"
  end

  Follower = Data.define(:client, :state, :sync_state, :replay_lag_seconds)

  # ⚠️ `now() - pg_last_xact_replay_timestamp()` is NOT replication lag on its own.
  # It is the age of the last transaction the standby replayed, so on an idle database
  # it climbs forever even though the standby is perfectly caught up. Reporting it raw
  # takes a healthy region out of rotation after 30 idle seconds.
  #
  # A standby that has replayed everything it received has receive_lsn = replay_lsn.
  # That is the real "am I behind?" test, and only when it fails does the timestamp
  # mean anything. On a primary both LSN functions are NULL, so the CASE returns 0.
  LAG_SQL = <<~SQL.freeze
    CASE
      WHEN NOT pg_is_in_recovery()                                 THEN 0
      WHEN pg_last_wal_receive_lsn() = pg_last_wal_replay_lsn()    THEN 0
      ELSE COALESCE(EXTRACT(EPOCH FROM now() - pg_last_xact_replay_timestamp()), 0)
    END
  SQL

  PROBE_SQL = <<~SQL.freeze
    SELECT
      pg_is_in_recovery()      AS in_recovery,
      host(inet_server_addr())  AS server,
      inet_server_port()       AS port,
      current_database()       AS database,
      #{LAG_SQL}               AS lag_seconds
  SQL

  # `pg_stat_replication` is the primary's own view of its standbys: one row per
  # connected replica. Empty means nothing is streaming, which is the failure you
  # want to notice before your users do.
  FOLLOWERS_SQL = <<~SQL.freeze
    SELECT
      host(client_addr)                 AS client,
      state,
      sync_state,
      EXTRACT(EPOCH FROM replay_lag)    AS replay_lag_seconds
    FROM pg_stat_replication
    ORDER BY client_addr
  SQL

  def self.probe(role)
    row = query(role, PROBE_SQL).first

    Probe.new(
      role: role,
      endpoint: endpoint(role),
      server: row["server"],
      port: row["port"],
      database: row["database"],
      in_recovery: row["in_recovery"],
      lag_seconds: row["lag_seconds"]&.to_f,
      error: nil
    )
  rescue StandardError => e
    Probe.new(role: role, endpoint: endpoint(role), server: nil, port: nil, database: nil, in_recovery: nil, lag_seconds: nil, error: e.message)
  end

  # "host:port" as configured for a role, without opening a connection.
  def self.endpoint(role)
    ApplicationRecord.connected_to(role: role) do
      config = ApplicationRecord.connection_db_config.configuration_hash
      [ config[:host], config[:port] ].compact.join(":").presence
    end
  rescue StandardError
    nil
  end

  # The latest pings as one specific database sees them, read explicitly through that
  # role. Side by side, the primary's list and the standby's list are the demo: a row
  # shows up in the first one, then in the second one a few milliseconds later.
  def self.recent_pings(role, limit: 6)
    ApplicationRecord.connected_to(role: role) do
      Ping.uncached { Ping.order(id: :desc).limit(limit).to_a }
    end
  rescue StandardError
    nil
  end

  # How long a row written on the primary takes to become visible on the standby,
  # measured from the app: poll the reading role until the row is there. It includes a
  # network round trip per poll, so it is an upper bound, which is fine for a demo.
  # nil if it did not show up within `timeout` seconds.
  def self.time_to_replica(ping_id, timeout: 3.0)
    # Open the reading connection before starting the clock, or the first poll pays for
    # a TCP handshake and SCRAM authentication and the demo reports 30 ms instead of 3.
    ApplicationRecord.connected_to(role: :reading) { ApplicationRecord.connection.verify! }

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    loop do
      # uncached: the query cache would otherwise answer every poll after the first one.
      found = ApplicationRecord.connected_to(role: :reading) { Ping.uncached { Ping.exists?(ping_id) } }
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

      return elapsed if found
      return nil if elapsed > timeout

      sleep 0.002
    end
  end

  def self.followers
    query(:writing, FOLLOWERS_SQL).map do |row|
      Follower.new(
        client: row["client"],
        state: row["state"],
        sync_state: row["sync_state"],
        replay_lag_seconds: row["replay_lag_seconds"]&.to_f
      )
    end
  rescue StandardError
    []
  end

  # Seconds the reading connection is behind the primary, or 0.0 when it is caught up
  # or is itself a primary. See LAG_SQL for why this is not a plain timestamp diff.
  def self.reading_lag
    query(:reading, "SELECT #{LAG_SQL} AS lag").first["lag"].to_f
  end

  # Note this goes through ApplicationRecord, not ActiveRecord::Base: `connects_to` was
  # declared on ApplicationRecord, so it is the class that owns the two roles. Asking
  # ActiveRecord::Base for role: :reading raises "No database connection defined for
  # 'reading' role" whenever nothing has loaded ApplicationRecord yet, which is exactly
  # what a health endpoint does on a lazily-loaded boot.
  def self.query(role, sql)
    ApplicationRecord.connected_to(role: role) do
      ApplicationRecord.connection.select_all(sql).to_a
    end
  end
  private_class_method :query
end
