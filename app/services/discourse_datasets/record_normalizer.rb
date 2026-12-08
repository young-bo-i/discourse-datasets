# frozen_string_literal: true

module DiscourseDatasets
  # Turns an upstream `datasets/get` record into the stored shape the page is
  # rendered from. Only known fields survive and every value is coerced to the
  # type the renderer expects. Absent values are left out rather than stored as
  # nil, matching upstream's "missing means missing" contract, so the stored
  # JSON and its digest only change when the dataset itself does.
  class RecordNormalizer
    # Bump when the stored shape changes; RerenderLayout does not refetch, so
    # a bump only matters together with a full sync.
    SCHEMA_VERSION = 1

    SOURCES = %w[pwc openml aws uci huggingface tfds].freeze
    LICENSE_GROUPS = %w[open noncommercial custom unknown].freeze
    LINK_KINDS = %w[homepage paper huggingface openml aws].freeze
    SCALE_SOURCES = %w[huggingface openml uci].freeze
    MEDIA_KINDS = %w[image audio video].freeze
    IMAGE_TYPES = %w[image/jpeg image/png image/webp].freeze

    DOI = %r{\A10\.\d{4,9}/\S+\z}
    OPENALEX_WORK = /\AW\d+\z/
    HF_REPO = %r{\A[\w.-]+/[\w.-]+\z}
    MAX_CELL_LENGTH = 300

    def self.normalize(record)
      new(record).normalize
    end

    def initialize(record)
      @record = record.is_a?(Hash) ? record.deep_stringify_keys : {}
    end

    def normalize
      slug = @record["slug"].to_s.strip.downcase
      if !Dataset::SLUG_FORMAT.match?(slug)
        raise ArgumentError, "invalid dataset slug: #{slug.inspect}"
      end

      name = text(@record["name"], 255)
      raise ArgumentError, "dataset #{slug} has no name" if name.blank?

      pack(
        schema_version: SCHEMA_VERSION,
        slug: slug,
        name: name,
        full_name: text(@record["full_name"], 500),
        source: choice(@record["source"], SOURCES),
        theme: text(@record["theme"], 50),
        theme_name: text(@record["theme_name"], 100),
        modalities: strings(@record["modalities"], max: 20, length: 100),
        tasks: strings(@record["tasks"], max: 100, length: 200),
        languages: strings(@record["languages"], max: 50, length: 100),
        summary: text(@record["summary"], 1_000),
        description: text(@record["description"], 8_000, multiline: true),
        description_source: choice(@record.dig("extra", "description_source"), %w[huggingface]),
        introduced_year: integer(@record["introduced_year"], min: 1000, max: 2100),
        homepage: url(@record["homepage"]),
        page_url: url(@record["page_url"]),
        license: license,
        samples_allowed: @record["samples_allowed"] == true,
        counts: counts,
        ids: ids,
        paper: paper,
        scale: scale,
        schema: schema_fields,
        sample: sample,
        links: links,
        loaders: loaders,
        extra: extra,
        bibtex: text(@record["bibtex"], 10_000, multiline: true),
        images: images,
        thumbnail_index: integer(@record.dig("thumbnail", "index"), min: 0, max: 99),
        related: related,
        task_pages: task_pages,
        collected_at: date(@record["collected_at"]),
      )
    end

    private

    def license
      pack(
        id: text(@record["license_id"], 100),
        name: text(@record["license_name"], 300),
        group: choice(@record["license_group"], LICENSE_GROUPS) || "unknown",
        url: url(@record["license_url"]),
      )
    end

    def counts
      pack(
        num_papers: integer(@record["num_papers"], min: 0),
        citation_count: integer(@record["citation_count"], min: 0),
        hf_downloads: integer(@record["hf_downloads"], min: 0),
        hf_likes: integer(@record["hf_likes"], min: 0),
        rows: integer(@record["rows"], min: 0),
        bytes: integer(@record["bytes"], min: 0),
        classes: integer(@record["classes"], min: 0),
      )
    end

    def ids
      hf_repo = text(@record["hf_repo"], 200)
      pack(
        hf_repo: hf_repo&.match?(HF_REPO) ? hf_repo : nil,
        openml_id: integer(@record["openml_id"], min: 1),
        aws_id: text(@record["aws_id"], 200),
      )
    end

    def paper
      raw = hash(@record["paper"])
      title = text(raw["title"], 1_000)
      return if title.blank?

      doi = text(raw["doi"], 300)
      openalex_id = text(raw["openalex_id"], 50)
      pack(
        title: title,
        doi: doi&.match?(DOI) ? doi : nil,
        year: integer(raw["year"], min: 1000, max: 2100),
        venue: text(raw["venue"], 500),
        authors: strings(raw["authors"], max: 6, length: 200),
        author_count: integer(raw["author_count"], min: 0),
        openalex_id: openalex_id&.match?(OPENALEX_WORK) ? openalex_id : nil,
        cited_by_count: integer(raw["cited_by_count"], min: 0),
        counts_by_year: citations_by_year(raw["counts_by_year"]),
      )
    end

    def citations_by_year(value)
      array(value)
        .filter_map do |entry|
          entry = hash(entry)
          year = integer(entry["year"], min: 1900, max: 2100)
          count = integer(entry["count"], min: 0)
          { year: year, count: count } if year && count
        end
        .uniq { |entry| entry[:year] }
        .sort_by { |entry| entry[:year] }
        .last(30)
    end

    def scale
      raw = hash(@record["scale"])
      source = choice(raw["source"], SCALE_SOURCES)
      return if source.nil?

      pack(
        source: source,
        config: text(raw["config"], 200),
        rows: integer(raw["rows"], min: 0),
        bytes: integer(raw["bytes"], min: 0),
        download_bytes: integer(raw["download_bytes"], min: 0),
        columns: integer(raw["columns"], min: 0),
        features: integer(raw["features"], min: 0),
        classes: integer(raw["classes"], min: 0),
        missing_values: integer(raw["missing_values"], min: 0),
        partial: raw["partial"] == true ? true : nil,
        splits: splits(raw["splits"]),
        uncounted_splits: strings(raw["uncounted_splits"], max: 50, length: 200),
      )
    end

    def splits(value)
      array(value)
        .first(50)
        .filter_map do |entry|
          entry = hash(entry)
          name = text(entry["name"], 200)
          next if name.blank?

          pack(
            name: name,
            rows: integer(entry["rows"], min: 0),
            estimated_rows: integer(entry["estimated_rows"], min: 0),
            bytes: integer(entry["bytes"], min: 0),
          )
        end
    end

    def schema_fields
      array(@record["schema"])
        .first(200)
        .filter_map do |entry|
          entry = hash(entry)
          name = text(entry["name"], 300)
          type = text(entry["type"], 200)
          next if name.blank? || type.blank?

          pack(
            name: name,
            type: type,
            classes: strings(entry["classes"], max: 50, length: 200),
            num_classes: integer(entry["num_classes"], min: 0),
            target: entry["target"] == true ? true : nil,
            fields: strings(entry["fields"], max: 20, length: 200),
            languages: strings(entry["languages"], max: 50, length: 50),
          )
        end
    end

    def sample
      raw = hash(@record["sample"])
      columns = array(raw["columns"]).first(50).map { |column| text(column, 200).to_s }
      return if columns.empty?

      rows =
        array(raw["rows"])
          .first(8)
          .filter_map do |row|
            next if !row.is_a?(Array)
            columns.each_index.map { |index| cell(row[index]) }
          end
      return if rows.empty?

      # Cells keep their nils: an empty cell is data, not a missing field.
      { split: text(raw["split"], 100), columns: columns, rows: rows }.compact
    end

    def cell(value)
      case value
      when String
        truncate(scrub(value), MAX_CELL_LENGTH)
      when Integer, Float, true, false, nil
        value
      when Hash
        if value.key?("image")
          index = integer(value["image"], min: 0, max: 99)
          index ? { image: index } : nil
        elsif value.key?("media")
          kind = choice(value["media"], MEDIA_KINDS)
          kind ? { media: kind } : nil
        else
          truncate(value.to_json, MAX_CELL_LENGTH)
        end
      else
        truncate(value.to_json, MAX_CELL_LENGTH)
      end
    end

    def links
      array(@record["links"])
        .filter_map do |entry|
          entry = hash(entry)
          kind = choice(entry["kind"], LINK_KINDS)
          href = url(entry["url"])
          { kind: kind, url: href } if kind && href
        end
        .uniq { |link| link[:kind] }
    end

    def loaders
      array(@record["loaders"])
        .first(12)
        .filter_map do |entry|
          entry = hash(entry)
          href = url(entry["url"])
          next if href.nil?

          pack(
            url: href,
            frameworks: strings(entry["frameworks"], max: 10, length: 50),
            repo: url(entry["repo"]),
          )
        end
    end

    def extra
      raw = hash(@record["extra"])
      pack(
        aws: aws(hash(raw["aws"])),
        variants: strings(raw["variants"], max: 30, length: 200),
        hf_configs: strings(raw["hf_configs"], max: 30, length: 200),
        hf_gated: raw["hf_gated"] == true ? true : nil,
      )
    end

    def aws(raw)
      resources =
        array(raw["resources"])
          .first(10)
          .filter_map do |entry|
            entry = hash(entry)
            resource =
              pack(
                description: text(entry["Description"], 1_000),
                arn: text(entry["ARN"], 500),
                region: text(entry["Region"], 100),
                type: text(entry["Type"], 100),
              )
            resource.presence
          end

      pack(
        managed_by: text(raw["managed_by"], 500),
        update_frequency: text(raw["update_frequency"], 300),
        tags: strings(raw["tags"], max: 30, length: 100),
        resources: resources,
        tutorials: strings(raw["tutorials"], max: 8, length: 300),
        publications: integer(raw["publications"], min: 0),
      ).presence
    end

    def images
      array(@record["images"])
        .first(4)
        .filter_map do |entry|
          entry = hash(entry)
          index = integer(entry["index"], min: 0, max: 99)
          mime = choice(entry["mime"], IMAGE_TYPES)
          next if index.nil? || mime.nil?

          pack(
            index: index,
            mime: mime,
            width: integer(entry["width"], min: 1),
            height: integer(entry["height"], min: 1),
          )
        end
        .uniq { |image| image[:index] }
    end

    def related
      array(@record["related"])
        .first(8)
        .filter_map do |entry|
          entry = hash(entry)
          slug = entry["slug"].to_s.strip.downcase
          name = text(entry["name"], 255)
          next if !Dataset::SLUG_FORMAT.match?(slug) || name.blank?

          pack(
            slug: slug,
            name: name,
            full_name: text(entry["full_name"], 500),
            theme: text(entry["theme"], 50),
            summary: text(entry["summary"], 400),
            introduced_year: integer(entry["introduced_year"], min: 1000, max: 2100),
            license_group: choice(entry["license_group"], LICENSE_GROUPS),
            num_papers: integer(entry["num_papers"], min: 0),
            citation_count: integer(entry["citation_count"], min: 0),
            rows: integer(entry["rows"], min: 0),
          )
        end
    end

    def task_pages
      array(@record["task_pages"]).filter_map do |entry|
        entry = hash(entry)
        name = text(entry["name"], 200)
        next if name.blank?

        pack(
          slug: text(entry["slug"], 200),
          name: name,
          main_theme: text(entry["main_theme"], 50),
          page_url: url(entry["page_url"]),
        )
      end
    end

    def pack(attributes)
      attributes.reject { |_key, value| value.nil? || (value.respond_to?(:empty?) && value.empty?) }
    end

    def hash(value)
      value.is_a?(Hash) ? value : {}
    end

    def array(value)
      value.is_a?(Array) ? value : []
    end

    def text(value, max_length, multiline: false)
      return if !value.is_a?(String) && !value.is_a?(Numeric)

      cleaned = scrub(value.to_s)
      cleaned =
        if multiline
          cleaned.gsub(/\r\n?/, "\n").gsub(/[ \t]+\n/, "\n").gsub(/\n{3,}/, "\n\n").strip
        else
          cleaned.gsub(/\s+/, " ").strip
        end
      truncate(cleaned, max_length).presence
    end

    def strings(value, max:, length:)
      array(value).filter_map { |item| text(item, length) }.uniq.first(max)
    end

    def choice(value, allowed)
      value = value.to_s.strip
      allowed.include?(value) ? value : nil
    end

    def integer(value, min: nil, max: nil)
      number =
        case value
        when Integer
          value
        when Float
          value.finite? ? value.round : nil
        when /\A-?\d+\z/
          value.to_i
        end
      return if number.nil?
      return if min && number < min
      return if max && number > max

      number
    end

    def url(value)
      return if !value.is_a?(String)

      candidate = value.strip
      return if candidate.length > 2_000

      uri = URI.parse(candidate)
      return if !%w[http https].include?(uri.scheme&.downcase) || uri.host.blank?

      candidate
    rescue URI::InvalidURIError
      nil
    end

    def date(value)
      text = value.to_s.strip
      text if text.match?(/\A\d{4}-\d{2}-\d{2}\z/)
    end

    # Control characters other than line breaks and tabs break JSON consumers
    # and render as garbage.
    def scrub(value)
      value.scrub("").gsub(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/, "")
    end

    def truncate(value, max_length)
      value.length > max_length ? "#{value[0, max_length - 1]}…" : value
    end
  end
end
