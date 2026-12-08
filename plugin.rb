# frozen_string_literal: true

# name: discourse-datasets
# about: Mirrors the Minicod classic machine-learning dataset catalogue as topics, one dataset per topic
# version: 0.1.0
# authors: enterscholar
# url: https://github.com/young-bo-i/discourse-datasets

enabled_site_setting :discourse_datasets_enabled

register_asset "stylesheets/common/discourse-datasets.scss"
register_asset "stylesheets/admin/discourse-datasets-admin.scss", :admin

register_svg_icon "database"

module ::DiscourseDatasets
  PLUGIN_NAME = "discourse-datasets"
end

require_relative "lib/discourse_datasets/engine"

add_admin_route "discourse_datasets.title", "discourse-datasets", use_new_show_route: true

after_initialize do
  require_relative "app/jobs/regular/discourse_datasets/sync_catalog"
  require_relative "app/jobs/scheduled/discourse_datasets/check_catalog_version"
  require_relative "app/jobs/scheduled/discourse_datasets/rerender_layout"

  register_modifier(:meta_data_content) do |content, type, context|
    next content if !SiteSetting.discourse_datasets_enabled

    begin
      case type
      when :title
        DiscourseDatasets::PageMeta.title(content, context[:url])
      when :description
        DiscourseDatasets::PageMeta.description(content, context[:url])
      else
        content
      end
    rescue StandardError => e
      Rails.logger.warn("[DiscourseDatasets] Meta #{type} failed: #{e.message}")
      content
    end
  end

  head_html = ->(controller) do
    next "" if !SiteSetting.discourse_datasets_enabled
    next "" if !controller.instance_of?(TopicsController)

    topic_view = controller.instance_variable_get(:@topic_view)
    category_id = SiteSetting.discourse_datasets_category_id.to_i
    next "" if topic_view.nil? || category_id.zero? || topic_view.topic.category_id != category_id

    begin
      DiscourseDatasets::PageMeta.keywords_tag(topic_view.topic) +
        DiscourseDatasets::PageMeta.structured_data_tag(topic_view)
    rescue StandardError => e
      Rails.logger.warn("[DiscourseDatasets] Head tags failed: #{e.message}")
      ""
    end
  end
  register_html_builder("server:before-head-close-crawler", &head_html)
  register_html_builder("server:before-head-close", &head_html)

  # A rebake re-cooks the first post from its plain-text raw; put the page
  # back. Plugin events only fire while the plugin is enabled, so turning it
  # back on re-renders every page (below) in case a rebake ran meanwhile.
  on(:before_post_process_cooked) do |doc, post|
    next if post&.post_number != 1
    next if post.topic&.category_id != SiteSetting.discourse_datasets_category_id.to_i

    dataset = DiscourseDatasets::Dataset.for_topic_id(post.topic_id)
    next if dataset.nil? || dataset.data.blank?

    begin
      data = dataset.normalized_data
      html =
        I18n.with_locale(SiteSetting.default_locale) do
          DiscourseDatasets::PageRenderer.new(
            data,
            category: post.topic.category,
            uploads: DiscourseDatasets::PageRenderer.uploads_for(data),
          ).render(outdated: dataset.outdated?)
        end

      doc.children.remove
      Nokogiri::HTML5.fragment(html).children.each { |child| doc.add_child(child.dup) }
      if dataset.summary.present?
        post.topic.update_excerpt(DiscourseDatasets::Dataset.excerpt_html(dataset.summary))
      end
    rescue StandardError => e
      Rails.logger.warn("[DiscourseDatasets] Re-rendering post #{post.id} failed: #{e.message}")
    end
  end

  on_enabled_change do |_old_value, new_value|
    if new_value
      PluginStore.remove(
        DiscourseDatasets::PLUGIN_NAME,
        Jobs::DiscourseDatasets::RerenderLayout::STATE_KEY,
      )
    end
  end

  # Syncs leave deleted topics alone, so a restored one may show an old page.
  on(:topic_recovered) do |topic|
    dataset = DiscourseDatasets::Dataset.for_topic_id(topic&.id)
    DiscourseDatasets::CookedRerenderer.new.rerender!(dataset) if dataset
  rescue StandardError => e
    Rails.logger.warn(
      "[DiscourseDatasets] Re-rendering restored topic #{topic&.id} failed: #{e.message}",
    )
  end

  Discourse::Application.routes.append do
    scope "/admin/datasets", constraints: AdminConstraint.new do
      get "/sync" => "discourse_datasets/admin_sync#show"
      post "/sync" => "discourse_datasets/admin_sync#create"
      post "/sync/pause" => "discourse_datasets/admin_sync#pause"
      post "/sync/resume" => "discourse_datasets/admin_sync#resume"
      post "/catalog/check" => "discourse_datasets/admin_sync#check_catalog"
    end

    get "/datasets/:slug" => "discourse_datasets/datasets#show",
        :constraints => {
          slug: /[a-z0-9][a-z0-9-]{0,127}/i,
        }
  end
end
