# frozen_string_literal: true

module DiscourseDatasets
  # schema.org `Dataset` markup for a dataset topic, the format Google Dataset
  # Search reads (https://developers.google.com/search/docs/appearance/structured-data/dataset).
  class StructuredData
    MAX_DESCRIPTION = 5_000
    MAX_KEYWORDS = 15
    MAX_VARIABLES = 50

    def initialize(dataset, topic, image_url: nil)
      @dataset = dataset
      @topic = topic
      @data = dataset.normalized_data
      @image_url = image_url
    end

    def as_json
      license = @data[:license] || {}
      paper = @data[:paper] || {}

      {
        "@context" => "https://schema.org",
        "@type" => "Dataset",
        "name" => @data[:name],
        "alternateName" => alternate_names.presence,
        "description" => description,
        "url" => "#{Discourse.base_url}#{@topic.relative_url}",
        "sameAs" => same_as.presence,
        "identifier" => @data[:slug],
        "keywords" => keywords.presence,
        "license" => license_url(license),
        "creator" =>
          Array(paper[:authors]).map { |name| { "@type" => "Person", "name" => name } }.presence,
        "citation" => (paper[:doi] ? "https://doi.org/#{paper[:doi]}" : paper[:title]),
        "datePublished" => @data[:introduced_year]&.to_s,
        "dateModified" => @topic.updated_at&.iso8601,
        "inLanguage" => Array(@data[:languages]).presence,
        "variableMeasured" =>
          Array(@data[:schema]).first(MAX_VARIABLES).map { |field| field[:name] }.presence,
        "image" => @image_url,
        "includedInDataCatalog" => catalog,
      }.compact
    end

    # The page's FAQ section as FAQPage markup, or nil when there is none.
    def faq_json
      items = DatasetFaq.new(@data).items
      return if items.empty?

      {
        "@context" => "https://schema.org",
        "@type" => "FAQPage",
        "mainEntity" =>
          items.map do |item|
            {
              "@type" => "Question",
              "name" => item.question,
              "acceptedAnswer" => {
                "@type" => "Answer",
                "text" => item.answer,
              },
            }
          end,
      }
    end

    private

    def alternate_names
      [@data[:full_name], @topic.title].compact_blank.uniq - [@data[:name]]
    end

    # Google wants 50–5,000 characters. The generated lead in the site's
    # language comes first, then the source's own English text.
    def description
      text = [
        DatasetSummary.new(@data).lead,
        @data[:description].presence || @data[:summary],
      ].compact_blank.join("\n\n")
      text.length > MAX_DESCRIPTION ? "#{text[0, MAX_DESCRIPTION - 1]}…" : text.presence
    end

    def same_as
      links = Array(@data[:links]).map { |link| link[:url] }
      ([@data[:homepage]] + links + [@data[:page_url]]).compact.uniq
    end

    def keywords
      labels =
        I18n.with_locale(SiteSetting.default_locale) do
          [TagManager.domain_name(@data)] + Tasks.primary_labels(@data, limit: MAX_KEYWORDS)
        end
      (labels + Array(@data[:modalities]) + Array(@data[:tasks])).compact_blank.uniq.first(
        MAX_KEYWORDS,
      )
    end

    def license_url(license)
      return license[:url] if license[:url].present?
      if license[:id]&.match?(/\A[A-Za-z0-9.+-]+\z/)
        "https://spdx.org/licenses/#{license[:id]}.html"
      end
    end

    def catalog
      category = @topic.category
      return if category.nil?

      {
        "@type" => "DataCatalog",
        "name" => "#{SiteSetting.title} · #{category.name}",
        "url" => "#{Discourse.base_url}#{category.url}",
      }
    end
  end
end
