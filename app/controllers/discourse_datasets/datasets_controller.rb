# frozen_string_literal: true

module DiscourseDatasets
  # Stable short links to a dataset's topic by its upstream slug. Pages link
  # related datasets this way, so their HTML never depends on which topics
  # existed when it was rendered.
  class DatasetsController < ::ApplicationController
    requires_plugin PLUGIN_NAME

    skip_before_action :check_xhr, :preload_json

    # GET /datasets/:slug(.json)
    def show
      slug = params[:slug].to_s.downcase
      raise Discourse::NotFound if !Dataset::SLUG_FORMAT.match?(slug)

      topic_id = Dataset.where(slug: slug).pick(:topic_id)
      topic = topic_id && Topic.find_by(id: topic_id)
      raise Discourse::NotFound if topic.nil? || !guardian.can_see?(topic)

      # HTML first: clients that accept anything, crawlers included, get the redirect.
      respond_to do |format|
        format.html { redirect_to topic.relative_url }
        format.json { render json: { url: topic.relative_url } }
      end
    end
  end
end
