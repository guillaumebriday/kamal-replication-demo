class Ping < ApplicationRecord
  validates :message, presence: true

  # Where the web container that wrote this row was running. Set on the app side,
  # so a row written in the US and read back in the EU still says "us".
  before_validation { self.region ||= Region.current }
end
