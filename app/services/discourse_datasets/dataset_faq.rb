# frozen_string_literal: true

module DiscourseDatasets
  # The questions people search about a dataset, answered from its record.
  # A question is only asked when the record can answer it, so every answer
  # is a fact rather than filler.
  class DatasetFaq
    Item = Struct.new(:question, :answer, keyword_init: true)

    MAX_TASKS = 5
    MAX_FIELDS = 6

    def initialize(data)
      @data = data || {}
    end

    def items
      return [] if name.blank?

      I18n.with_locale(SiteSetting.default_locale) do
        [what, volume, license, download, paper, fields].compact
      end
    end

    private

    def name
      @data[:name].to_s
    end

    def what
      domain = TagManager.domain_name(@data)
      labels = Tasks.primary_labels(@data, limit: MAX_TASKS)
      return if domain.blank? && labels.empty?

      answer = +""
      answer << t("what_theme", name: name, theme: domain) if domain.present?
      answer << t("what_tasks", tasks: labels.join(t("list_separator"))) if labels.any?
      item("what_q", answer)
    end

    def volume
      counts = @data[:counts] || {}
      scale = @data[:scale] || {}
      rows = counts[:rows] || scale[:rows]
      size = counts[:bytes] || scale[:bytes]
      return if rows.nil? && size.nil?

      parts = []
      if rows
        splits = Array(scale[:splits]).select { |split| split[:rows] }
        breakdown = splits.map { |split| "#{split[:name]} #{NumberFormat.delimited(split[:rows])}" }
        rows_text = t("volume_rows", count: NumberFormat.delimited(rows))
        rows_text +=
          t("volume_splits", splits: breakdown.join(t("list_separator"))) if breakdown.size > 1
        parts << rows_text
      end
      parts << t("volume_size", size: NumberFormat.size(size)) if size
      if scale[:download_bytes]
        parts << t("volume_download", size: NumberFormat.size(scale[:download_bytes]))
      end
      item("volume_q", "#{parts.join(t("clause_separator"))}#{t("sentence_end")}")
    end

    def license
      license = @data[:license] || {}
      group = license[:group] || "unknown"
      license_name = license[:id].presence || license[:name].presence
      answer = +""
      answer << t("license_named", name: name, license: license_name) if license_name
      answer << I18n.t("discourse_datasets.render.license_explain.#{group}")
      item("license_q", answer)
    end

    def download
      ids = @data[:ids] || {}
      ways = []
      ways << t("download_hf", repo: ids[:hf_repo]) if ids[:hf_repo]
      ways << t("download_openml", id: ids[:openml_id]) if ids[:openml_id]
      ways << t("download_aws", id: ids[:aws_id]) if ids[:aws_id]
      host = host_of(@data[:homepage])
      ways << t("download_homepage", host: host) if host
      return if ways.empty?

      item("download_q", "#{ways.join(t("ways_separator"))}#{t("sentence_end")}")
    end

    def paper
      paper = @data[:paper] || {}
      return if paper[:title].blank?

      answer = +t("paper_title", name: name, title: paper[:title])
      venue = [paper[:venue], paper[:year]].compact_blank.join(", ")
      answer << t("paper_venue", venue: venue) if venue.present?
      authors = Array(paper[:authors]).first(3)
      answer << t("paper_authors", authors: authors.join(", ")) if authors.any?
      answer << t("paper_cite")
      item("paper_q", answer)
    end

    def fields
      schema = Array(@data[:schema])
      return if schema.empty?

      listed =
        schema
          .first(MAX_FIELDS)
          .map do |field|
            classes = field[:num_classes] || Array(field[:classes]).size.nonzero?
            if classes
              t("field_with_classes", name: field[:name], type: field[:type], count: classes)
            else
              t("field", name: field[:name], type: field[:type])
            end
          end
      answer = t("fields_a", count: schema.size, fields: listed.join(t("list_separator")))
      answer += t("fields_more") if schema.size > MAX_FIELDS
      item("fields_q", "#{answer}#{t("sentence_end")}")
    end

    def item(question_key, answer)
      Item.new(question: t(question_key, name: name), answer: answer.strip)
    end

    def host_of(url)
      host = URI.parse(url.to_s).host.to_s.delete_prefix("www.")
      host.presence
    rescue URI::InvalidURIError
      nil
    end

    def t(key, **opts)
      I18n.t("discourse_datasets.faq.#{key}", **opts)
    end
  end
end
