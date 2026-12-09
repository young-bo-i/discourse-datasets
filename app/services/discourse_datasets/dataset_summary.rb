# frozen_string_literal: true

module DiscourseDatasets
  # Sentences in the site's language built from a dataset's facts: a lead
  # paragraph for the page and a shorter meta description. Upstream prose is
  # English only, which does little for searches on a Chinese site.
  class DatasetSummary
    MAX_LENGTH = 160
    MAX_TASKS = 3
    # Roughly the most-used 5% of the catalogue; "classic" would be untrue
    # for the rest.
    CLASSIC_PAPERS = 100

    def initialize(data)
      @data = data || {}
    end

    # The meta description and topic excerpt: whole clauses within
    # MAX_LENGTH, then what the page covers when that still fits.
    def to_s
      localized do
        clauses = [intro, tasks, year, rows, papers].compact
        sentence = join_within(clauses, MAX_LENGTH - t("sentence_end").length)
        with_closing = "#{sentence}#{t("sentence_end")}#{t("closing", name: name)}"
        with_closing.length <= MAX_LENGTH ? with_closing : "#{sentence}#{t("sentence_end")}"
      end
    end

    # The opening paragraph of the page, with every fact there is.
    def lead
      localized do
        clauses = [intro, tasks, year, rows_and_classes, size, license, papers, citations].compact
        "#{clauses.join(t("clause_separator"))}#{t("sentence_end")}"
      end
    end

    private

    def localized
      return "" if name.blank?
      I18n.with_locale(SiteSetting.default_locale) { yield }
    end

    def name
      @data[:name].to_s
    end

    def counts
      @data[:counts] || {}
    end

    def scale
      @data[:scale] || {}
    end

    def intro
      classic = counts[:num_papers].to_i >= CLASSIC_PAPERS
      domain = TagManager.domain_name(@data)
      return t(classic ? "intro_plain_classic" : "intro_plain", name: name) if domain.blank?

      t(classic ? "intro_classic" : "intro", name: name, theme: domain)
    end

    def tasks
      labels = Tasks.primary_labels(@data, limit: MAX_TASKS)
      t("tasks", tasks: labels.join(t("list_separator"))) if labels.any?
    end

    def year
      t("year", year: @data[:introduced_year]) if @data[:introduced_year]
    end

    def rows
      value = counts[:rows] || scale[:rows]
      t("rows", count: NumberFormat.delimited(value)) if value
    end

    def rows_and_classes
      classes = counts[:classes] || scale[:classes]
      parts = [rows, (t("classes", count: NumberFormat.delimited(classes)) if classes)].compact
      parts.join(t("list_separator")).presence
    end

    def size
      value = counts[:bytes] || scale[:bytes]
      t("size", size: NumberFormat.size(value)) if value
    end

    def license
      license = @data[:license] || {}
      license_name = license[:id].presence || license[:name].presence
      t("license", name: license_name) if license_name
    end

    def papers
      value = counts[:num_papers]
      t("papers", count: NumberFormat.delimited(value)) if value.to_i.positive?
    end

    def citations
      value = counts[:citation_count]
      t("citations", count: NumberFormat.delimited(value)) if value.to_i.positive?
    end

    # The first clause always stays; later ones only while the result fits.
    def join_within(clauses, limit)
      separator = t("clause_separator")
      clauses
        .drop(1)
        .reduce(clauses.first.to_s) do |sentence, clause|
          candidate = "#{sentence}#{separator}#{clause}"
          candidate.length > limit ? sentence : candidate
        end
    end

    def t(key, **opts)
      I18n.t("discourse_datasets.summary.#{key}", **opts)
    end
  end
end
