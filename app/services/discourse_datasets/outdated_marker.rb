# frozen_string_literal: true

module DiscourseDatasets
  # Soft delete for datasets upstream stopped listing. The topic and its URL
  # stay, with a notice at the top of the page, so search engines and links
  # keep working. A later sync that finds the dataset again clears the flag
  # (see TopicUpserter).
  class OutdatedMarker
    def initialize(rerenderer: CookedRerenderer.new)
      @rerenderer = rerenderer
    end

    # Returns true when the dataset was newly marked.
    def mark!(dataset)
      return false if dataset.outdated?

      Dataset.transaction do
        dataset.update!(outdated_at: Time.current, pending_sync_run_id: nil)
        @rerenderer.rerender!(dataset) if dataset.topic_id
      end
      true
    end
  end
end
