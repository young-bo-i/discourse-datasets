# frozen_string_literal: true

module DiscourseDatasets
  # Spaces requests evenly to stay under a per-second rate. Thread-safe, so
  # concurrent fetchers can share one instance and one budget.
  class RequestThrottle
    def self.configured_rate
      [SiteSetting.discourse_datasets_api_rate_limit.to_i, 1].max
    end

    def initialize(rate: self.class.configured_rate)
      @mutex = Mutex.new
      @interval = 1.0 / rate
      @next_slot_at = 0.0
    end

    def throttle!
      wait =
        @mutex.synchronize do
          now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          slot = [@next_slot_at, now].max
          @next_slot_at = slot + @interval
          slot - now
        end

      sleep(wait) if wait.positive?
    end
  end
end
