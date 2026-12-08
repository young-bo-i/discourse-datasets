# frozen_string_literal: true

module Jobs
  module DiscourseDatasets
    # With discourse_datasets_auto_sync on, starts an incremental sync when
    # upstream has loaded a different catalogue than the last completed sync
    # saw. Upstream replaces the catalogue as a whole, so its package hash says
    # whether anything can have changed; checking costs one API call.
    class CheckCatalogVersion < ::Jobs::Scheduled
      every 6.hours

      def execute(_args)
        if !SiteSetting.discourse_datasets_enabled || !SiteSetting.discourse_datasets_auto_sync
          return
        end
        if !::DiscourseDatasets::ApiClient.configured? || ::DiscourseDatasets::Dataset.category.nil?
          return
        end
        # An admin who paused a run wants it left alone.
        current = ::DiscourseDatasets::SyncRun.current
        return if current&.running? || current&.paused?

        client = ::DiscourseDatasets::ApiClient.new
        package = client.catalog_stats.to_h["package_sha256"]
        last_completed = ::DiscourseDatasets::SyncRun.last_completed
        synced = last_completed&.catalog&.dig("package_sha256")
        return if package.present? && package == synced && !retry_due?(last_completed)

        ::DiscourseDatasets::SyncRun.start!(user: Discourse.system_user, mode: :incremental)
      rescue ::DiscourseDatasets::SyncRun::StartError, ::DiscourseDatasets::ApiClient::Error => e
        Rails.logger.warn("[DiscourseDatasets::CheckCatalogVersion] #{e.class}: #{e.message}")
      ensure
        client&.finish!
      end

      private

      # Datasets that failed, or whose images did, wait for the next sync. With
      # an unchanged catalogue that is a daily incremental sync, which walks the
      # catalogue (about 140 calls) and fetches only those.
      def retry_due?(last_completed)
        return false if last_completed&.completed_at.nil? || last_completed.completed_at > 1.day.ago

        ::DiscourseDatasets::Dataset.where(
          card_digest: ["", ::DiscourseDatasets::CatalogSyncer::IMAGES_RETRY_DIGEST],
        ).exists?
      end
    end
  end
end
