# frozen_string_literal: true

module DiscourseDatasets
  # Page title, meta description, keywords and structured data for dataset
  # topics. Title and description run for every meta tag core renders, so
  # they read a few columns rather than the whole record.
  module PageMeta
    Page = Struct.new(:topic_id, :title, :summary, :theme, :tasks, keyword_init: true)

    PAGE_SQL = <<~SQL
      SELECT t.id AS topic_id, t.title, d.summary,
             d.data ->> 'theme' AS theme,
             d.data ->> 'theme_name' AS theme_name,
             d.data -> 'tasks' AS tasks
      FROM discourse_datasets_datasets d
      JOIN topics t ON t.id = d.topic_id
      WHERE d.topic_id = :topic_id
        AND t.category_id = :category_id
        AND t.deleted_at IS NULL
      LIMIT 1
    SQL

    # The <title>, og:title and twitter:title, with the configured keywords
    # placed right after the dataset name so search results do not cut them.
    #
    # <title> gets content that core already escaped (an html_safe buffer),
    # og:title gets plain text that is escaped later; the result keeps to
    # whichever it was given.
    def self.title(content, url)
      suffix = SiteSetting.discourse_datasets_title_suffix
      return content if suffix.blank?

      page = page_for(url)
      return content if page.nil?

      escaped = content.html_safe?
      encode = ->(text) { escaped ? ERB::Util.html_escape(text).to_s : text.to_s }
      suffix = encode.call(suffix)
      return content if content.include?(suffix)

      prefix = "#{encode.call(page.title)} - "
      title =
        if content.start_with?(prefix)
          "#{prefix}#{suffix} - #{content.delete_prefix(prefix)}"
        else
          "#{content} - #{suffix}"
        end
      escaped ? title.html_safe : title
    end

    def self.description(content, url)
      template = SiteSetting.discourse_datasets_meta_description
      return content if template.blank?

      page = page_for(url)
      return content if page.nil?

      resolve(template, page).presence || content
    end

    def self.keywords_tag(topic)
      template = SiteSetting.discourse_datasets_meta_keywords
      return "" if template.blank? || topic.nil?

      page = page_for_topic(topic.id)
      return "" if page.nil?

      keywords =
        resolve(template, page, topic: topic).split(/\s*,\s*/).compact_blank.uniq.join(", ")
      if keywords.present?
        %(<meta name="keywords" content="#{ERB::Util.html_escape(keywords)}">)
      else
        ""
      end
    end

    def self.structured_data_tag(topic_view)
      topic = topic_view&.topic
      return "" if topic.nil?

      dataset = Dataset.for_topic_id(topic.id)
      return "" if dataset.nil? || dataset.data.blank?

      json = StructuredData.new(dataset, topic, image_url: absolute(topic_view.image_url)).as_json
      # Upstream text must not be able to close the script element.
      payload = ERB::Util.json_escape(json.to_json)
      %(<script type="application/ld+json">#{payload}</script>)
    end

    def self.page_for(url)
      page_for_topic(Dataset.topic_id_from_url(url))
    end

    def self.page_for_topic(topic_id)
      category_id = SiteSetting.discourse_datasets_category_id.to_i
      return if topic_id.blank? || category_id.zero?

      row = DB.query(PAGE_SQL, topic_id: topic_id, category_id: category_id).first
      return if row.nil?

      tasks = row.tasks.is_a?(String) ? JSON.parse(row.tasks) : Array(row.tasks)
      Page.new(
        topic_id: row.topic_id,
        title: row.title,
        summary: row.summary,
        theme: TagManager.theme_name(theme: row.theme, theme_name: row.theme_name),
        tasks: tasks,
      )
    rescue JSON::ParserError
      nil
    end

    def self.resolve(template, page, topic: nil)
      values = {
        "title" => page.title,
        "summary" => page.summary,
        "theme" => page.theme,
        "tasks" => Array(page.tasks).first(5).join(", "),
        "site_name" => SiteSetting.title,
      }
      if template.include?("{{tags}}") || template.include?("{{category}}")
        topic ||= Topic.includes(:tags, :category).find_by(id: page.topic_id)
        values["tags"] = topic&.tags&.map(&:name)&.join(", ")
        values["category"] = topic&.category&.name
      end

      template
        .gsub(/\{\{(\w+)\}\}/) { values[$1].to_s }
        .gsub(/(,\s*){2,}/, ", ")
        .gsub(/\s+-\s+-\s+/, " - ")
        .strip
        .gsub(/\A[,\s-]+|[,\s-]+\z/, "")
    end

    def self.absolute(url)
      return if url.blank?
      url.start_with?("http", "//") ? url : "#{Discourse.base_url}#{url}"
    end

    private_class_method :page_for, :page_for_topic, :resolve, :absolute
  end
end
