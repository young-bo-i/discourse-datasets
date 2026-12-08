# frozen_string_literal: true

module DiscourseDatasets
  class AdminSyncController < ::Admin::AdminController
    requires_plugin PLUGIN_NAME

    HISTORY_LIMIT = 8

    # GET /admin/datasets/sync
    def show
      render_json_dump(
        sync_run: SyncRun.current&.summary,
        history: SyncRun.latest.offset(1).limit(HISTORY_LIMIT).map(&:summary),
        local: {
          datasets: Dataset.count,
          topics: Dataset.with_topic.count,
          outdated: Dataset.outdated.count,
          last_synced_at: SyncRun.last_completed&.completed_at,
          catalog: SyncRun.last_completed&.catalog,
        },
        setup: {
          api_key: ApiClient.configured?,
          category: category_json,
          auto_sync: SiteSetting.discourse_datasets_auto_sync,
        },
      )
    end

    # POST /admin/datasets/sync
    def create
      mode = params[:mode] == "full" ? :full : :incremental
      limit = params[:limit].presence&.to_i
      sync_run = SyncRun.start!(user: current_user, mode: mode, limit: limit)
      render_json_dump({ sync_run: sync_run.summary }, status: :created)
    rescue SyncRun::StartError => e
      render_json_error(e.message)
    end

    # POST /admin/datasets/sync/pause
    def pause
      current_run.pause!
      head :no_content
    rescue SyncRun::StartError => e
      render_json_error(e.message)
    end

    # POST /admin/datasets/sync/resume
    def resume
      sync_run = current_run
      sync_run.resume!(user: current_user)
      render_json_dump({ sync_run: sync_run.summary })
    rescue SyncRun::StartError => e
      render_json_error(e.message)
    end

    # POST /admin/datasets/catalog/check
    # Asks upstream which catalogue it has loaded. Billed as one API call.
    def check_catalog
      ApiClient.ensure_configured!
      client = ApiClient.new
      render_json_dump(catalog: client.catalog_stats)
    rescue ApiClient::Error => e
      render_json_error(e.message)
    ensure
      client&.finish!
    end

    private

    def current_run
      SyncRun.current || raise(Discourse::NotFound)
    end

    def category_json
      category = Dataset.category
      { id: category.id, name: category.name, url: category.url } if category
    end
  end
end
