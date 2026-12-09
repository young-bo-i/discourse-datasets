# frozen_string_literal: true

module DiscourseDatasets
  # Page title, meta description, keywords and structured data for dataset
  # topics. Title and description run for every meta tag core renders, so
  # they read a few columns rather than the whole record.
  module PageMeta
    Page =
      Struct.new(
        :topic_id,
        :title,
        :name,
        :summary,
        :theme,
        :theme_name,
        :tasks,
        :task_pages,
        keyword_init: true,
      ) do
        def data
          { name: name, theme: theme, theme_name: theme_name, tasks: tasks, task_pages: task_pages }
        end
      end

    MAX_KEYWORD_TASKS = 3

    PAGE_SQL = <<~SQL
      SELECT t.id AS topic_id, t.title, d.name, d.summary,
             d.data ->> 'theme' AS theme,
             d.data ->> 'theme_name' AS theme_name,
             d.data -> 'tasks' AS tasks,
             d.data -> 'task_pages' AS task_pages
      FROM discourse_datasets_datasets d
      JOIN topics t ON t.id = d.topic_id
      WHERE d.topic_id = :topic_id
        AND t.category_id = :category_id
        AND t.deleted_at IS NULL
      LIMIT 1
    SQL

    # The <title> and og:title, built from discourse_datasets_title_template.
    # <title> gets content core already escaped (an html_safe buffer) and
    # ends with the site name; og:title gets plain text that is escaped later.
    def self.title(content, url)
      template = SiteSetting.discourse_datasets_title_template
      return content if template.blank?

      page = page_for(url)
      return content if page.nil?

      title = resolve(template, page)
      return content if title.blank?

      if content.html_safe?
        "#{ERB::Util.html_escape(title)} - #{ERB::Util.html_escape(SiteSetting.title)}".html_safe
      else
        title
      end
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

      structured = StructuredData.new(dataset, topic, image_url: absolute(topic_view.image_url))
      [structured.as_json, structured.faq_json].compact.map { |json| script_tag(json) }.join
    end

    def self.script_tag(json)
      # Upstream text must not be able to close the script element.
      %(<script type="application/ld+json">#{ERB::Util.json_escape(json.to_json)}</script>)
    end

    def self.page_for(url)
      page_for_topic(Dataset.topic_id_from_url(url))
    end

    def self.page_for_topic(topic_id)
      category_id = SiteSetting.discourse_datasets_category_id.to_i
      return if topic_id.blank? || category_id.zero?

      row = DB.query(PAGE_SQL, topic_id: topic_id, category_id: category_id).first
      return if row.nil?

      Page.new(
        topic_id: row.topic_id,
        title: row.title,
        name: row.name,
        summary: row.summary,
        theme: row.theme,
        theme_name: row.theme_name,
        tasks: json_array(row.tasks),
        task_pages: json_array(row.task_pages).map { |entry| entry.to_h.symbolize_keys },
      )
    end

    def self.json_array(value)
      parsed = value.is_a?(String) ? JSON.parse(value) : value
      parsed.is_a?(Array) ? parsed : []
    rescue JSON::ParserError
      []
    end

    def self.resolve(template, page, topic: nil)
      values = I18n.with_locale(SiteSetting.default_locale) { placeholder_values(page) }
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

    def self.placeholder_values(page)
      data = page.data
      domain = TagManager.domain_name(data)
      task_labels = Tasks.primary_labels(data, limit: MAX_KEYWORD_TASKS)

      {
        "title" => page.title,
        "name" => page.name,
        "summary" => page.summary,
        "theme" => TagManager.theme_name(data),
        "focus" =>
          task_labels.first || domain || I18n.t("discourse_datasets.render.focus_fallback"),
        "tasks" =>
          (task_labels.presence || Tasks.primary(data).first(MAX_KEYWORD_TASKS)).join(", "),
        "long_tail" => long_tail(page, domain, task_labels),
        "site_name" => SiteSetting.title,
      }
    end

    # Name variants people search with, then the task and theme listings
    # the dataset belongs to.
    def self.long_tail(page, domain, task_labels)
      name = page.name.presence || page.title
      terms = I18n.t("discourse_datasets.render.keyword_variants", name: name).split(/\s*,\s*/)
      terms += task_labels.map { |label| I18n.t("discourse_datasets.tags.task", name: label) }
      terms << TagManager.theme_tag(page.data) if domain.present?
      terms.compact_blank.uniq.join(", ")
    end

    def self.absolute(url)
      return if url.blank?
      url.start_with?("http", "//") ? url : "#{Discourse.base_url}#{url}"
    end

    private_class_method :page_for,
                         :page_for_topic,
                         :json_array,
                         :resolve,
                         :placeholder_values,
                         :long_tail,
                         :absolute,
                         :script_tag
  end
end
