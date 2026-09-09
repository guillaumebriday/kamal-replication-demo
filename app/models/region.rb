# The region this container was deployed to. Set by `env.clear.APP_REGION` in the
# Kamal destination files, so every page can say which side of the ocean served it.
module Region
  def self.current
    ENV.fetch("APP_REGION", "local")
  end

  def self.hostname
    @hostname ||= ENV["HOSTNAME"].presence || Socket.gethostname
  end
end
