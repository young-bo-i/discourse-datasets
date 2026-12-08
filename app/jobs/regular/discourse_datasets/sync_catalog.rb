# frozen_string_literal: true

module Jobs
  module DiscourseDatasets
    class SyncCatalog < ::Jobs::Base
      sidekiq_options retry: 0, queue: "low"

      class LeaseLostError < StandardError
      end

      CHANNEL = "/datasets/sync"
      # A job that finds the lease taken waits for the holder to stop, e.g.
      # after a quick pause and resume. The lease outlives a dead job by at
      # most SyncLease::TTL, so this many tries always outlasts it.
      LEASE_RETRY_DELAY = 30.seconds
      MAX_LEASE_RETRIES = 20

      def execute(args)
        sync_run_id = args[:sync_run_id]
        acquired =
          ::DiscourseDatasets::SyncLease.synchronize(
            on_renew: -> do
              ::DiscourseDatasets::SyncRun.find_by(id: sync_run_id)&.touch_heartbeat!
            end,
          ) { |lease| sync(sync_run_id, lease) }
        return if acquired

        # Waiting covers both a quick pause and resume, and a job Sidekiq put
        # back on the queue while the old one was still letting go.
        tries = args[:lease_tries].to_i + 1
        if tries <= MAX_LEASE_RETRIES &&
             ::DiscourseDatasets::SyncRun.active.where(id: sync_run_id).exists?
          Jobs.enqueue_in(
            LEASE_RETRY_DELAY,
            self.class,
            sync_run_id: sync_run_id,
            lease_tries: tries,
          )
        end
      end

      private

      def sync(sync_run_id, lease)
        return if !claim(sync_run_id)

        @sync_run = ::DiscourseDatasets::SyncRun.find(sync_run_id)
        publish("processing")

        syncer =
          ::DiscourseDatasets::CatalogSyncer.new(
            sync_run: @sync_run,
            progress: ->(progress) { publish("processing", progress) },
            cancel_check: -> do
              # Without the lease another job may already be working on the run.
              if lease.lost?
                raise LeaseLostError, I18n.t("discourse_datasets.sync.errors.lease_lost")
              end
              !::DiscourseDatasets::SyncRun.where(id: sync_run_id, status: :processing).exists?
            end,
          )
        stats = syncer.run!

        @sync_run.update!(status: :completed, completed_at: Time.current, stats: stats)
        publish("completed")
      rescue ::DiscourseDatasets::CatalogSyncer::PausedError
        publish("paused")
      rescue StandardError => e
        Rails.logger.error(
          "[DiscourseDatasets::SyncCatalog] Failed: #{e.class}: #{e.message}\n" \
            "#{e.backtrace&.first(10)&.join("\n")}",
        )
        fail!(e.message) if @sync_run
      end

      # The lease guarantees no other job works on the run, so a run left
      # `processing` by a job Sidekiq put back on the queue is taken over too.
      def claim(sync_run_id)
        now = Time.current
        ::DiscourseDatasets::SyncRun
          .where(id: sync_run_id, status: %i[pending processing])
          .update_all(
            [
              "status = :processing, started_at = COALESCE(started_at, :now), completed_at = NULL, " \
                "error_message = NULL, updated_at = :now, " \
                "checkpoint = checkpoint || jsonb_build_object('heartbeat', :heartbeat::bigint)",
              {
                processing: ::DiscourseDatasets::SyncRun.statuses[:processing],
                now: now,
                heartbeat: now.to_i,
              },
            ],
          )
          .positive?
      end

      def fail!(message)
        return if !::DiscourseDatasets::SyncRun.exists?(id: @sync_run.id)

        @sync_run.update!(status: :failed, error_message: message, completed_at: Time.current)
        publish("failed")
      end

      def publish(status, progress = {})
        MessageBus.publish(
          CHANNEL,
          {
            sync_run_id: @sync_run.id,
            status: status,
            error_message: (@sync_run.error_message if status == "failed"),
          }.merge(progress),
          user_ids: [@sync_run.user_id],
        )
      end
    end
  end
end
