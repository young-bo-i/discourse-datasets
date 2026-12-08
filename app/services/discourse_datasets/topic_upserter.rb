# frozen_string_literal: true

module DiscourseDatasets
  # Creates or updates the topic that mirrors one dataset.
  #
  # The page HTML is rewritten on every pass so renderer changes reach every
  # topic, but `updated_at` (and with it the sitemap <lastmod> and the search
  # index) only moves when the record itself changed. Topics are never bumped,
  # so a sync does not flood the latest list.
  class TopicUpserter
    # Smaller images make poor link previews and topic thumbnails.
    MIN_TOPIC_IMAGE_SIZE = 200

    def initialize(category:, tag_manager: TagManager.new, user: Discourse.system_user)
      @category = category
      @tag_manager = tag_manager
      @user = user
    end

    # Returns :created, :updated, :unchanged, or :skipped for a topic an admin
    # deleted: the record is kept up to date, the topic is left alone, and it
    # is rendered from the record if it is ever restored.
    def upsert!(dataset, normalized)
      digest = Digest::MD5.hexdigest(normalized.to_json)
      summary = DatasetSummary.new(normalized).to_s
      topic = dataset.topic_id && Topic.with_deleted.find_by(id: dataset.topic_id)

      if topic&.trashed?
        store!(dataset, normalized, digest: digest, summary: summary, topic_id: topic.id)
        return :skipped
      end

      uploads = PageRenderer.uploads_for(normalized)
      renderer = PageRenderer.new(normalized, category: @category, uploads: uploads)
      html, raw =
        I18n.with_locale(SiteSetting.default_locale) do
          [renderer.render, renderer.render_plain_text]
        end

      changed = topic.nil? || digest != dataset.data_digest || dataset.outdated?
      outcome =
        if topic
          update_topic!(topic, normalized[:name], html: html, raw: raw, changed: changed)
          changed ? :updated : :unchanged
        else
          topic = create_topic!(normalized[:name], html: html, raw: raw)
          :created
        end

      excerpt = Dataset.excerpt_html(summary)
      topic.update_excerpt(excerpt) if topic.excerpt != excerpt
      apply_images!(topic, renderer, uploads.keys)
      @tag_manager.apply!(topic, normalized)
      # After the tags, which the index includes.
      SearchIndexer.index(topic.first_post, force: true) if changed && topic.first_post

      store!(dataset, normalized, digest: digest, summary: summary, topic_id: topic.id)
      outcome
    end

    private

    def store!(dataset, normalized, digest:, summary:, topic_id:)
      dataset.update!(
        topic_id: topic_id,
        name: normalized[:name],
        data: normalized,
        data_digest: digest,
        summary: summary,
        fetched_at: Time.current,
        outdated_at: nil,
      )
    end

    def create_topic!(title, html:, raw:)
      post =
        PostCreator.new(
          @user,
          title: title,
          raw: raw,
          category: @category.id,
          skip_validations: true,
          skip_jobs: true,
          import_mode: true,
        ).create!

      post.update_columns(cooked: html, baked_version: Post::BAKED_VERSION)
      topic = post.topic
      attrs = title_attrs(topic, title)
      topic.update_columns(attrs) if attrs.present?
      topic
    end

    def update_topic!(topic, title, html:, raw:, changed:)
      now = Time.current

      if (post = topic.first_post)
        attrs = { raw: raw, cooked: html, baked_version: Post::BAKED_VERSION }
        attrs[:updated_at] = now if changed
        post.update_columns(attrs)
      end

      attrs = title_attrs(topic, title)
      attrs[:updated_at] = now if changed
      topic.update_columns(attrs) if attrs.present?
    end

    # Keeps the upstream name exactly: topic creation prettifies titles, and
    # short names such as "MNIST" are below the minimum title length anyway.
    def title_attrs(topic, title)
      return {} if topic.title == title

      { title: title, fancy_title: nil, slug: Slug.for(title) }
    end

    def apply_images!(topic, renderer, upload_ids)
      post = topic.first_post
      # Without a reference the orphan-upload cleanup would delete them.
      UploadReference.ensure_exist!(upload_ids: upload_ids, target: post) if post

      thumbnail = renderer.thumbnail_upload
      image_id = thumbnail&.id if large_enough?(thumbnail)
      topic.update_columns(image_upload_id: image_id) if topic.image_upload_id != image_id
      post.update_columns(image_upload_id: image_id) if post && post.image_upload_id != image_id
    end

    def large_enough?(upload)
      upload && upload.width.to_i >= MIN_TOPIC_IMAGE_SIZE &&
        upload.height.to_i >= MIN_TOPIC_IMAGE_SIZE
    end
  end
end
