# frozen_string_literal: true

module DiscourseDatasets
  # One sentence in the site's language built from a dataset's facts, for the
  # meta description and the topic excerpt. Upstream prose is English only,
  # which does little for a search snippet on a Chinese site.
  class DatasetSummary
    MAX_LENGTH = 160
    MAX_TASKS = 3

    def initialize(data)
      @data = data || {}
    end

    def to_s
      I18n.with_locale(SiteSetting.default_locale) { build }
    end

    private

    def build
      name = @data[:name].to_s
      return "" if name.blank?

      theme = TagManager.theme_name(@data)
      clauses = [
        theme.present? ? t("intro", name: name, theme: theme) : t("intro_plain", name: name),
      ]

      scale = @data[:scale] || {}
      counts = @data[:counts] || {}
      clauses << t("year", year: @data[:introduced_year]) if @data[:introduced_year]

      rows = counts[:rows] || scale[:rows]
      classes = counts[:classes] || scale[:classes]
      size = counts[:bytes] || scale[:bytes]
      volume = []
      volume << t("rows", count: NumberFormat.delimited(rows)) if rows
      volume << t("classes", count: NumberFormat.delimited(classes)) if classes
      volume << t("size", size: NumberFormat.size(size)) if size
      clauses << volume.join(t("list_separator")) if volume.any?

      tasks = Array(@data[:tasks]).first(MAX_TASKS)
      clauses << t("tasks", tasks: tasks.join(t("list_separator"))) if tasks.any?

      license = @data[:license] || {}
      license_name = license[:id].presence || license[:name].presence
      clauses << t("license", name: license_name) if license_name

      if counts[:num_papers].to_i.positive?
        clauses << t("papers", count: NumberFormat.delimited(counts[:num_papers]))
      end
      if counts[:citation_count].to_i.positive?
        clauses << t("citations", count: NumberFormat.delimited(counts[:citation_count]))
      end

      # Whole clauses only: a cut in the middle of a number reads as a wrong number.
      separator = t("clause_separator")
      ending = t("sentence_end")
      sentence = clauses.first
      clauses
        .drop(1)
        .each do |clause|
          candidate = "#{sentence}#{separator}#{clause}"
          break if candidate.length + ending.length > MAX_LENGTH
          sentence = candidate
        end
      "#{sentence}#{ending}"
    end

    def t(key, **opts)
      I18n.t("discourse_datasets.summary.#{key}", **opts)
    end
  end
end
