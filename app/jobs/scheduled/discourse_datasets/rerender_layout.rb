# frozen_string_literal: true

module Jobs
  module DiscourseDatasets
    # Rewrites every dataset first post once per renderer layout version, so a
    # deploy that changes the page markup is not left showing old HTML under
    # the new stylesheet. Progress is saved per batch and picked up by the next
    # run if the process dies.
    class RerenderLayout < ::Jobs::Scheduled
      every 10.minutes
      sidekiq_options queue: "low"

      STATE_KEY = "rendered_layout"
      BATCH_PAUSE = 0.5

      def execute(_args)
        return if !SiteSetting.discourse_datasets_enabled
        return if ::DiscourseDatasets::Dataset.category.nil?

        target = ::DiscourseDatasets::PageRenderer::LAYOUT_VERSION
        state = PluginStore.get(::DiscourseDatasets::PLUGIN_NAME, STATE_KEY) || {}
        return if state["version"].to_i >= target

        after_id = state["target"].to_i == target ? state["after_id"].to_i : 0
        result =
          ::DiscourseDatasets::CookedRerenderer
            .new
            .rerender_all!(after_id: after_id, pause: BATCH_PAUSE) do |progress|
              save_state(state.merge("target" => target, "after_id" => progress.last_id))
            end

        save_state(
          "version" => target,
          "completed_at" => Time.zone.now.iso8601,
          "failed" => result.failed,
        )
      end

      private

      def save_state(state)
        PluginStore.set(::DiscourseDatasets::PLUGIN_NAME, STATE_KEY, state)
      end
    end
  end
end
