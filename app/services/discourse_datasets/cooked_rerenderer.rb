# frozen_string_literal: true

module DiscourseDatasets
  # Rewrites dataset first posts, and their tags, from the records already
  # stored: after a renderer, stylesheet or tag naming change, or when a
  # dataset is marked outdated. It makes no upstream requests and leaves
  # updated_at alone, so sitemaps and search stay put.
  class CookedRerenderer
    BATCH_SIZE = 200

    Result = Struct.new(:rendered, :skipped, :failed, :last_id, keyword_init: true)

    def initialize(category: Dataset.category)
      raise Discourse::InvalidParameters.new(:discourse_datasets_category_id) if category.nil?
      @category = category
      @tag_manager = TagManager.new
    end

    # Walks datasets by id so a stopped run can resume from `after_id`, and
    # yields the running result after every batch.
    def rerender_all!(after_id: 0, pause: 0)
      result = Result.new(rendered: 0, skipped: 0, failed: 0, last_id: after_id)

      loop do
        batch = Dataset.with_topic.where("id > ?", result.last_id).order(:id).limit(BATCH_SIZE).to_a
        break if batch.empty?

        rerender_batch(batch, result)
        result.last_id = batch.last.id
        yield result if block_given?
        sleep(pause) if pause.positive?
      end

      # Only a pass over every dataset knows which tags are still in use.
      @tag_manager.prune_groups! if after_id.zero?
      TagManager.reconcile_counts! if result.rendered.positive?
      result
    end

    # Returns true when the post was rewritten.
    def rerender!(dataset)
      data = dataset.normalized_data
      post_id = Post.where(topic_id: dataset.topic_id, post_number: 1).pick(:id)
      return false if post_id.nil? || data.blank?

      write(dataset, post_id, data, PageRenderer.uploads_for(data))
    end

    private

    def rerender_batch(batch, result)
      post_ids =
        Post.where(topic_id: batch.map(&:topic_id), post_number: 1).pluck(:topic_id, :id).to_h
      datas = batch.to_h { |dataset| [dataset.id, dataset.normalized_data] }
      upload_ids =
        datas.values.flat_map do |data|
          Array(data[:images]).filter_map { |image| image[:upload_id] }
        end
      uploads = upload_ids.empty? ? {} : Upload.where(id: upload_ids).index_by(&:id)

      batch.each do |dataset|
        post_id = post_ids[dataset.topic_id]
        data = datas[dataset.id]
        if post_id.nil? || data.blank?
          result.skipped += 1
          next
        end

        if write(dataset, post_id, data, uploads)
          result.rendered += 1
        else
          result.skipped += 1
        end
      rescue StandardError => e
        result.failed += 1
        Rails.logger.warn(
          "[DiscourseDatasets::CookedRerenderer] Dataset #{dataset.slug} failed: #{e.class}: #{e.message}",
        )
      end
    end

    # A sync may write newer data at the same time. The dataset row is locked
    # first, the same order a sync takes, and the page is only written while
    # the record and its outdated flag are still the ones it was rendered from.
    def write(dataset, post_id, data, uploads)
      html =
        I18n.with_locale(SiteSetting.default_locale) do
          PageRenderer.new(data, category: @category, uploads: uploads).render(
            outdated: dataset.outdated?,
          )
        end
      summary = DatasetSummary.new(data).to_s

      Dataset.transaction do
        digest, outdated_at = Dataset.lock.where(id: dataset.id).pick(:data_digest, :outdated_at)
        next false if digest != dataset.data_digest || outdated_at.present? != dataset.outdated?

        Post.where(id: post_id).update_all(cooked: html, baked_version: Post::BAKED_VERSION)
        sync_title(dataset.topic_id, Dataset.topic_title(data[:name]))
        @tag_manager.apply_to_topic_id!(dataset.topic_id, data)
        if summary != dataset.summary
          dataset.update_columns(summary: summary)
          Topic.where(id: dataset.topic_id).update_all(excerpt: Dataset.excerpt_html(summary))
        end
        true
      end
    end

    # Titles follow the naming rule too, without touching updated_at; the
    # search index picks the new title up in the background.
    def sync_title(topic_id, title)
      changed =
        Topic
          .where(id: topic_id)
          .where.not(title: title)
          .update_all(title: title, fancy_title: nil, slug: Slug.for(title))
      SearchIndexer.queue_post_reindex(topic_id) if changed.positive?
    end
  end
end
