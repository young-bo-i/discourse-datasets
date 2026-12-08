# frozen_string_literal: true

module DiscourseDatasets
  # Lets one sync job work at a time. Sidekiq puts a running job back on the
  # queue when it shuts down, so without this a restarted job could run next to
  # one that is still finishing. The lease is renewed while the job runs and
  # lapses by itself when the process dies.
  class SyncLease
    KEY = "discourse_datasets_sync_lease"
    TTL = 5.minutes
    RENEW_INTERVAL = 1.minute

    RENEW_SCRIPT = DiscourseRedis::EvalHelper.new <<~LUA
      if redis.call("get", KEYS[1]) == ARGV[1] then
        return redis.call("pexpire", KEYS[1], ARGV[2])
      end
      return 0
    LUA

    RELEASE_SCRIPT = DiscourseRedis::EvalHelper.new <<~LUA
      if redis.call("get", KEYS[1]) == ARGV[1] then
        return redis.call("del", KEYS[1])
      end
      return 0
    LUA

    # Yielded to the block; `lost?` turns true once a renewal finds the lease
    # gone (evicted, or Redis restarted), after which another job may start.
    class Handle
      def initialize
        @lost = false
      end

      def lost!
        @lost = true
      end

      def lost?
        @lost
      end
    end

    def self.held?
      Discourse.redis.exists?(KEY)
    end

    # Runs the block while holding the lease and returns true, or returns
    # false without running it when another job holds the lease. `on_renew`
    # runs on the renewal thread after every renewal.
    def self.synchronize(on_renew: nil)
      token = SecureRandom.hex(16)
      return false if !Discourse.redis.set(KEY, token, nx: true, ex: TTL.to_i)

      stop = Queue.new
      handle = Handle.new
      renewer = start_renewer(token, stop, on_renew, handle)
      begin
        yield handle
      ensure
        stop << :stop
        renewer.join
        RELEASE_SCRIPT.eval(Discourse.redis, [Discourse.redis.namespace_key(KEY)], [token])
      end
      true
    end

    def self.start_renewer(token, stop, on_renew, handle)
      db = RailsMultisite::ConnectionManagement.current_db

      Thread.new do
        RailsMultisite::ConnectionManagement.with_connection(db) do
          until stop.pop(timeout: RENEW_INTERVAL.to_f)
            if !renew(token)
              handle.lost!
              break
            end

            begin
              ActiveRecord::Base.connection_pool.with_connection { on_renew&.call }
            rescue StandardError => e
              Rails.logger.warn("[DiscourseDatasets::SyncLease] Heartbeat failed: #{e.message}")
            end
          end
        end
      end
    end

    # False only when the lease now belongs to someone else. A Redis error
    # keeps the renewer going so the next tick can retry.
    def self.renew(token)
      RENEW_SCRIPT
        .eval(
          Discourse.redis,
          [Discourse.redis.namespace_key(KEY)],
          [token, TTL.in_milliseconds.to_i],
        )
        .to_i
        .positive?
    rescue StandardError => e
      Rails.logger.warn("[DiscourseDatasets::SyncLease] Renewal failed: #{e.message}")
      true
    end
    private_class_method :start_renewer, :renew
  end
end
