# frozen_string_literal: true

module DiscourseDatasets
  # One sync of the upstream catalogue: walk the catalogue, fetch the records
  # that need it, then mark datasets that upstream no longer lists as outdated.
  # Runs are kept as history; only the newest one can be active.
  class SyncRun < ActiveRecord::Base
    self.table_name = "discourse_datasets_sync_runs"

    class StartError < StandardError
    end

    # The lease renewer refreshes the heartbeat every minute, so a run this
    # quiet has no live job behind it.
    STALE_THRESHOLD = 5.minutes
    HISTORY_SIZE = 20
    MAX_TRIAL_LIMIT = 500

    enum :mode, { incremental: 0, full: 1 }, prefix: true
    enum :status, { pending: 0, processing: 1, completed: 2, failed: 3, paused: 4 }
    enum :phase, { catalog: 0, details: 1, retire: 2, finished: 3 }, prefix: true

    belongs_to :user

    scope :latest, -> { order(id: :desc) }

    def self.current
      latest.first
    end

    # The last sync that saw the whole catalogue; trial runs only see its start.
    def self.last_completed
      completed.where(limit_count: nil).latest.first
    end

    def self.running?
      current&.running? || false
    end

    # `limit` makes a trial run: only the first that many datasets of the
    # catalogue, and nothing is marked outdated.
    def self.start!(user:, mode:, limit: nil)
      if limit && !limit.to_i.between?(1, MAX_TRIAL_LIMIT)
        raise StartError,
              I18n.t("discourse_datasets.sync.errors.invalid_limit", max: MAX_TRIAL_LIMIT)
      end

      DistributedMutex.synchronize("discourse_datasets_sync_start") do
        raise StartError, I18n.t("discourse_datasets.sync.errors.already_running") if running?
        ensure_startable!

        # A stale run's job is gone, but marking it failed also stops it for
        # good should it ever come back.
        active.find_each(&:mark_interrupted!)
        run = create!(user_id: user.id, mode: mode, status: :pending, limit_count: limit&.to_i)
        prune_history!
        Jobs.enqueue(Jobs::DiscourseDatasets::SyncCatalog, sync_run_id: run.id)
        run
      end
    end

    def self.ensure_startable!
      ApiClient.ensure_configured!
      if Dataset.category.nil?
        raise StartError, I18n.t("discourse_datasets.errors.missing_category")
      end
    rescue ApiClient::AuthError => e
      raise StartError, e.message
    end

    def self.active
      where(status: %i[pending processing])
    end

    def self.prune_history!
      keep_ids = latest.limit(HISTORY_SIZE).pluck(:id)
      where.not(id: keep_ids).delete_all
    end
    private_class_method :prune_history!

    def resume!(user:)
      DistributedMutex.synchronize("discourse_datasets_sync_start") do
        reload
        raise StartError, I18n.t("discourse_datasets.sync.errors.cannot_resume") if !can_resume?
        self.class.ensure_startable!

        # Pending with a fresh heartbeat: the job claims pending runs, and an
        # old heartbeat would make the run look stale straight away. Progress
        # goes to the admin who resumed.
        update!(
          status: :pending,
          user_id: user.id,
          error_message: nil,
          checkpoint: (checkpoint || {}).merge("heartbeat" => Time.current.to_i),
        )
        Jobs.enqueue(Jobs::DiscourseDatasets::SyncCatalog, sync_run_id: id)
      end
    end

    def pause!
      raise StartError, I18n.t("discourse_datasets.sync.errors.not_running") if !running?
      update!(status: :paused)
    end

    def mark_interrupted!
      update!(
        status: :failed,
        error_message: I18n.t("discourse_datasets.sync.errors.interrupted"),
        completed_at: Time.current,
      )
    end

    def trial?
      limit_count.present?
    end

    def active?
      pending? || processing?
    end

    def stale?
      active? && heartbeat_at < STALE_THRESHOLD.ago
    end

    def running?
      active? && !stale?
    end

    def can_resume?
      paused? || failed? || stale?
    end

    def heartbeat_at
      heartbeat = checkpoint.is_a?(Hash) ? checkpoint["heartbeat"] : nil
      heartbeat ? Time.zone.at(heartbeat.to_i) : started_at || created_at
    end

    def touch_heartbeat!
      self
        .class
        .where(id: id)
        .update_all(
          [
            "checkpoint = checkpoint || jsonb_build_object('heartbeat', :heartbeat::bigint)",
            { heartbeat: Time.current.to_i },
          ],
        )
    end

    def summary
      {
        id: id,
        mode: mode,
        limit: limit_count,
        status: stale? ? "failed" : status,
        phase: phase,
        catalog: catalog || {},
        processed: checkpoint_value("processed"),
        total: checkpoint_value("total"),
        stats: stats || {},
        error_message:
          stale? ? I18n.t("discourse_datasets.sync.errors.interrupted") : error_message,
        can_resume: can_resume?,
        started_at: started_at,
        completed_at: completed_at,
      }
    end

    private

    def checkpoint_value(key)
      checkpoint.is_a?(Hash) ? checkpoint[key].to_i : 0
    end
  end
end
