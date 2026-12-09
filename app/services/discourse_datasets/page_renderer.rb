# frozen_string_literal: true

module DiscourseDatasets
  # Renders a dataset's normalized record into the cooked HTML of its first
  # post: a dataset card with a header, key figures, a data preview and the
  # details, plus a sidebar with licence and provenance.
  #
  # The output is written straight to `cooked`, past Discourse's sanitizer, so
  # every value from upstream must go through `h` and every upstream URL
  # through `safe_url`. Interpolated I18n strings are escaped after
  # interpolation; none of the templates contain markup.
  class PageRenderer
    # Bump when the markup changes in a way the stylesheet depends on, or when
    # titles or tag names change; Jobs::DiscourseDatasets::RerenderLayout then
    # rewrites every dataset page, title and tag set from the stored records.
    LAYOUT_VERSION = 4

    MAX_HEAD_TASKS = 8
    MAX_STATS = 8
    MAX_SCHEMA_FIELDS = 60
    MAX_SCHEMA_CLASSES = 12
    MAX_AWS_COMMANDS = 2
    SPLIT_SHADES = 5
    TINY_IMAGE = 64
    URL_PATTERN = %r{https?://[^\s<>"'`]+}
    TRAILING_PUNCTUATION = /[.,;:!?)\]}'"，。；：！？）】]+\z/
    S3_BUCKET_ARN = %r{\Aarn:aws:s3:::([a-z0-9][a-z0-9.\-]{1,62})(/[^\s]*)?\z}
    HF_DATASET_PATH = %r{\A/datasets/([^/?#]+(?:/[^/?#]+)?)}
    TYPE_FAMILIES = {
      "image" => "media",
      "audio" => "media",
      "video" => "media",
      "string" => "text",
      "large_string" => "text",
      "text" => "text",
      "class_label" => "label",
      "nominal" => "label",
      "bool" => "number",
      "numeric" => "number",
    }.freeze

    def initialize(data, category: nil, uploads: {})
      @data = data.is_a?(Hash) ? data : {}
      @category = category
      @uploads = uploads || {}
    end

    # Upload rows for the images a record refers to, keyed by id, so callers
    # can render many records with one query each.
    def self.uploads_for(data)
      ids = Array(data[:images]).filter_map { |image| image[:upload_id] }
      ids.empty? ? {} : Upload.where(id: ids).index_by(&:id)
    end

    def render(outdated: false)
      parts = [
        (render_outdated_notice if outdated),
        render_head,
        render_lead,
        render_stats,
        render_body,
        render_related,
        render_footer,
      ]

      # The table of contents comes from the DiscoTOC theme component, which
      # reads headings inside a top-level `d-wrap`.
      %(<article class="ds-dataset d-wrap" data-dataset="#{h(@data[:slug])}">\n#{parts.compact.join("\n")}\n</article>)
    end

    # The post's raw: plain text that stands in for the page wherever raw is
    # shown (edit history, /raw, email digests).
    def render_plain_text
      [
        Dataset.topic_title(@data[:name]),
        @data[:full_name],
        DatasetSummary.new(@data).lead,
        @data[:summary],
        page_url,
      ].compact_blank.join("\n\n")
    end

    def thumbnail_upload
      image = images.find { |entry| entry[:index] == @data[:thumbnail_index] } || images.first
      image && upload_for(image)
    end

    private

    def name
      @data[:name].to_s
    end

    def counts
      @data[:counts] || {}
    end

    def license
      @data[:license] || {}
    end

    def ids
      @data[:ids] || {}
    end

    def paper
      @data[:paper] || {}
    end

    def scale
      @data[:scale] || {}
    end

    def images
      Array(@data[:images])
    end

    def page_url
      safe_url(@data[:page_url])
    end

    def theme_label
      TagManager.theme_name(@data)
    end

    def source_label
      t("sources.#{@data[:source]}", default: @data[:source].to_s)
    end

    def upload_for(image)
      upload = @uploads[image[:upload_id]]
      upload if upload&.url.present?
    end

    def upload_src(upload)
      UrlHelper.cook_url(upload.url, secure: upload.secure?)
    end

    def tag_names
      @tag_names ||= TagManager.tag_names(@data)
    end

    # The category-scoped listing for one of the dataset's own tags.
    def facet_href(group, name = nil)
      names = tag_names[group] || []
      tag = name ? names.find { |candidate| candidate == TagManager.clean(name) } : names.first
      return if tag.nil?

      encoded = UrlHelper.encode_component(tag)
      if @category
        "#{Discourse.base_path}/tags#{@category.url}/#{encoded}"
      else
        "#{Discourse.base_path}/tag/#{encoded}"
      end
    end

    def t(key, **opts)
      I18n.t("discourse_datasets.render.#{key}", **opts)
    end

    # A plain String, not a SafeBuffer: appending markup to a SafeBuffer would
    # escape that markup again.
    def h(text)
      return "" if text.nil?
      String.new(ERB::Util.html_escape(text.to_s))
    end

    def safe_url(value)
      return if !value.is_a?(String)

      uri = URI.parse(value.strip)
      value.strip if %w[http https].include?(uri.scheme&.downcase) && uri.host.present?
    rescue URI::InvalidURIError
      nil
    end

    def host_label(url)
      URI.parse(url.to_s).host.to_s.delete_prefix("www.").presence || url.to_s
    rescue URI::InvalidURIError
      url.to_s
    end

    # A dataset often lists several Hugging Face mirrors; the repo tells
    # them apart where the host alone would repeat.
    def loader_label(url)
      uri = URI.parse(url.to_s)
      repo = uri.path.to_s[HF_DATASET_PATH, 1] if uri.host.to_s.delete_prefix("www.") ==
        "huggingface.co"
      repo ? "Hugging Face · #{repo}" : host_label(url)
    rescue URI::InvalidURIError
      url.to_s
    end

    def fmt(number)
      NumberFormat.delimited(number)
    end

    def bytes(value)
      NumberFormat.size(value)
    end

    def link_attrs(href)
      %(href="#{h(href)}" target="_blank" rel="noopener nofollow ugc")
    end

    def badge(label, modifier = nil, href: nil)
      return if label.blank?

      css = ["ds-badge", ("--#{modifier}" if modifier)].compact.join(" ")
      if href
        %(<a class="#{css}" href="#{h(href)}">#{h(label)}</a>)
      else
        %(<span class="#{css}">#{h(label)}</span>)
      end
    end

    def chip(inner_html, modifier = nil)
      css = ["ds-chip", ("--#{modifier}" if modifier)].compact.join(" ")
      %(<span class="#{css}">#{inner_html}</span>)
    end

    def linked_chip(label, modifier, href)
      inner = h(label)
      inner = %(<a class="ds-chip__link" href="#{h(href)}">#{inner}</a>) if href
      chip(inner, modifier)
    end

    def button(href, label, modifier = nil)
      href = safe_url(href)
      return if href.nil?

      css = ["ds-button", ("--#{modifier}" if modifier)].compact.join(" ")
      %(<a class="#{css}" #{link_attrs(href)}>#{h(label)}<span class="ds-button__out" aria-hidden="true">↗</span></a>)
    end

    def section(key, title, body, note: nil)
      return if body.blank?

      note_html = note.present? ? %(<p class="ds-section__note">#{h(note)}</p>) : ""
      %(<section class="ds-section --#{key.to_s.tr("_", "-")}"><h2 class="ds-section__title">#{h(title)}</h2>#{note_html}#{body}</section>)
    end

    def card(title, body, modifier = nil)
      return if body.blank?

      css = ["ds-card", ("--#{modifier}" if modifier)].compact.join(" ")
      %(<div class="#{css}"><p class="ds-card__title" role="heading" aria-level="3">#{h(title)}</p>#{body}</div>)
    end

    def facts(items)
      rows =
        items.filter_map do |label, value_html|
          %(<div><dt>#{h(label)}</dt><dd>#{value_html}</dd></div>) if value_html.present?
        end
      rows.empty? ? "" : %(<dl class="ds-facts">#{rows.join}</dl>)
    end

    # `headers` and cells are markup already.
    def table(headers, rows, modifier = nil)
      return "" if rows.empty?

      head = headers.map { |header| %(<th scope="col">#{header}</th>) }.join
      body = rows.map { |cells| "<tr>#{cells.map { |cell| "<td>#{cell}</td>" }.join}</tr>" }.join
      css = ["ds-table", ("--#{modifier}" if modifier)].compact.join(" ")
      %(<div class="ds-table-wrap"><table class="#{css}"><thead><tr>#{head}</tr></thead><tbody>#{body}</tbody></table></div>)
    end

    def type_badge(type)
      %(<span class="ds-type --#{type_family(type)}">#{h(type)}</span>)
    end

    def type_family(type)
      key = type.to_s.downcase
      TYPE_FAMILIES.fetch(key) do
        if key.match?(/\A(u?int|float|double|decimal)/)
          "number"
        elsif key.match?(/\A(list|sequence|struct|dict|array|translation)/) || key.include?("<")
          "nested"
        else
          "other"
        end
      end
    end

    def tiny?(image)
      [image[:width].to_i, image[:height].to_i].max.between?(1, TINY_IMAGE)
    end

    def dimensions(image)
      return "" if image[:width].to_i <= 0 || image[:height].to_i <= 0
      %( width="#{image[:width].to_i}" height="#{image[:height].to_i}")
    end

    def image_tag(upload, image, css, index)
      alt = t("image_alt", name: name, index: index)
      %(<img class="#{css}" src="#{h(upload_src(upload))}" alt="#{h(alt)}"#{dimensions(image)} loading="lazy">)
    end

    # Escapes prose and turns the http(s) URLs in it into links.
    def linkify(text)
      result = +""
      position = 0
      text
        .to_s
        .scan(URL_PATTERN) do
          match = Regexp.last_match
          url = match[0].sub(TRAILING_PUNCTUATION, "")
          result << h(text[position...match.begin(0)])
          href = safe_url(url)
          result << (href ? %(<a #{link_attrs(href)}>#{h(url)}</a>) : h(url))
          position = match.begin(0) + url.length
        end
      result << h(text.to_s[position..])
    end

    def paragraphs(text)
      text
        .to_s
        .split(/\n{2,}/)
        .map(&:strip)
        .reject(&:empty?)
        .map do |paragraph|
          "<p>#{paragraph.split("\n").map { |line| linkify(line) }.join("<br>")}</p>"
        end
        .join
    end

    # Main tasks first, then the rest in source order.
    def ordered_tasks
      (Tasks.primary(@data) + Array(@data[:tasks])).uniq
    end

    def task_chip(task, full: false)
      label = Tasks.label(task)
      href = label && facet_href(:task, I18n.t("discourse_datasets.tags.task", name: label))
      modifier = Tasks.primary(@data).include?(task) ? "task-main" : "task"
      inner = h(label || task)
      if full && label
        inner = %(#{inner}<span class="ds-chip__en" lang="en">#{h(task)}</span>)
      elsif !label
        inner = %(<span lang="en">#{inner}</span>)
      end
      inner = %(<a class="ds-chip__link" href="#{h(href)}">#{inner}</a>) if href
      chip(inner, modifier)
    end

    def render_outdated_notice
      %(<div class="ds-notice --outdated" role="alert">#{h(t("outdated_notice"))}</div>)
    end

    def render_head
      <<~HTML
        <header class="ds-head">
        #{render_head_media}
        <div class="ds-head__body">
        #{render_head_badges}
        <p class="ds-head__title" role="heading" aria-level="2">#{h(name)}</p>
        #{%(<p class="ds-head__full" lang="en">#{h(@data[:full_name])}</p>) if @data[:full_name].present?}
        #{render_head_tags}
        #{render_head_links}
        </div>
        </header>
      HTML
    end

    def render_head_media
      upload = thumbnail_upload
      if upload
        image = images.find { |entry| entry[:upload_id] == upload.id } || {}
        %(<div class="ds-head__media#{" --tiny" if tiny?(image)}">#{image_tag(upload, image, "ds-head__image", 1)}</div>)
      else
        initials = name.scan(/[[:alnum:]]/).first(3).join.upcase
        %(<div class="ds-head__media --mark" aria-hidden="true"><span class="ds-head__mark">#{h(initials)}</span></div>)
      end
    end

    def render_head_badges
      group = license[:group] || "unknown"
      badges = [
        badge(theme_label, "theme", href: facet_href(:theme)),
        badge(t("license_badge.#{group}"), "license-#{group}", href: facet_href(:license)),
        (badge(t("released", year: @data[:introduced_year])) if @data[:introduced_year]),
        badge(source_label, "source"),
        (badge(t("samples_allowed"), "samples") if @data[:samples_allowed]),
      ]
      %(<div class="ds-head__badges">#{badges.compact.join}</div>)
    end

    def render_head_tags
      chips =
        Array(@data[:modalities]).map do |modality|
          label = TagManager.modality_label(modality)
          linked_chip(label, "modality", facet_href(:modality, label))
        end
      # Off-theme tasks are often noise from the source; the tasks section
      # still lists them.
      all_tasks = Array(@data[:tasks])
      shown = (Tasks.primary(@data).presence || all_tasks).first(MAX_HEAD_TASKS)
      chips += shown.map { |task| task_chip(task) }
      if all_tasks.size > shown.size
        chips << %(<span class="ds-head__more">#{h(t("more_tasks", count: all_tasks.size))}</span>)
      end
      return if chips.empty?

      %(<div class="ds-head__tags">#{chips.join}</div>)
    end

    def render_head_links
      links = Array(@data[:links]).index_by { |link| link[:kind] }
      buttons = [
        button(links.dig("homepage", :url) || @data[:homepage], t("link_homepage"), "primary"),
        button(links.dig("paper", :url), t("link_paper")),
        button(links.dig("huggingface", :url), "Hugging Face"),
        button(links.dig("openml", :url), "OpenML"),
        button(links.dig("aws", :url), t("link_aws")),
      ].compact
      return if buttons.empty?

      %(<div class="ds-head__links">#{buttons.join}</div>)
    end

    def render_lead
      lead = DatasetSummary.new(@data).lead
      %(<p class="ds-lead">#{h(lead)}</p>) if lead.present?
    end

    def render_stats
      rows = counts[:rows] || scale[:rows]
      cards = [
        stat(t("stat_rows"), fmt(rows), rows_note),
        stat(
          t("stat_size"),
          bytes(counts[:bytes] || scale[:bytes]),
          (t("stat_download", size: bytes(scale[:download_bytes])) if scale[:download_bytes]),
        ),
        stat(t("stat_classes"), fmt(counts[:classes] || scale[:classes])),
        fields_stat,
        stat(t("stat_papers"), fmt(counts[:num_papers]), t("stat_papers_note")),
        stat(
          t("stat_citations"),
          fmt(counts[:citation_count] || paper[:cited_by_count]),
          t("stat_citations_note"),
        ),
        stat(t("stat_downloads"), fmt(counts[:hf_downloads]), t("stat_downloads_note")),
        stat(t("stat_likes"), fmt(counts[:hf_likes])),
      ].compact.first(MAX_STATS)
      return if cards.empty?

      %(<section class="ds-stats" aria-label="#{h(t("stats_label"))}">#{cards.join}</section>)
    end

    def stat(label, value, note = nil)
      return if value.blank?

      note_html = note.present? ? %(<span class="ds-stat__note">#{h(note)}</span>) : ""
      %(<div class="ds-stat"><span class="ds-stat__label">#{h(label)}</span><span class="ds-stat__value">#{h(value)}</span>#{note_html}</div>)
    end

    def rows_note
      splits = Array(scale[:splits]).select { |split| split[:rows] }
      return if splits.size < 2
      return t("stat_rows_total") if splits.size > 3

      splits.map { |split| "#{split[:name]} #{fmt(split[:rows])}" }.join(" · ")
    end

    def fields_stat
      if scale[:features]
        stat(t("stat_features"), fmt(scale[:features]))
      elsif scale[:columns]
        stat(t("stat_fields"), fmt(scale[:columns]))
      elsif @data[:schema].present?
        stat(t("stat_fields"), fmt(Array(@data[:schema]).size))
      end
    end

    def render_body
      main = [
        render_about,
        render_sample,
        render_scale,
        render_schema,
        render_usage,
        render_paper,
        render_tasks,
        render_faq,
      ].compact
      aside = [
        aside_license,
        aside_languages,
        aside_aws,
        aside_variants,
        aside_hf_configs,
        aside_provenance,
      ].compact

      <<~HTML
        <div class="ds-layout">
        <div class="ds-layout__main">#{main.join}</div>
        #{%(<aside class="ds-layout__aside">#{aside.join}</aside>) if aside.any?}
        </div>
      HTML
    end

    def render_about
      return if @data[:description].blank?

      note =
        if @data[:description_source] == "huggingface"
          t("about_hf_note")
        else
          t("about_note", source: source_label)
        end
      body = %(<div class="ds-prose" lang="en">#{paragraphs(@data[:description])}</div>)
      section(:about, t("section_about", name: name), body, note: note)
    end

    def render_sample
      gallery = render_gallery
      sample = @data[:sample]

      if sample.blank?
        return if gallery.empty? && !(@data[:samples_allowed] == false && @data[:schema].present?)

        body = gallery
        body += %(<p class="ds-empty">#{h(t("sample_not_allowed"))}</p>) if @data[
          :samples_allowed
        ] == false
        return section(:sample, t("section_sample"), body)
      end

      types = Array(@data[:schema]).to_h { |field| [field[:name], field[:type]] }
      headers =
        Array(sample[:columns]).map do |column|
          header = %(<span class="ds-col">#{h(column)}</span>)
          types[column] ? "#{header}#{type_badge(types[column])}" : header
        end
      rows = Array(sample[:rows]).map { |row| Array(row).map { |cell| sample_cell(cell) } }
      note =
        if sample[:split].present?
          t("sample_note", split: sample[:split], count: rows.size)
        else
          t("sample_note_head", count: rows.size)
        end

      section(:sample, t("section_sample"), gallery + table(headers, rows, "sample"), note: note)
    end

    def render_gallery
      items =
        images.filter_map do |image|
          upload = upload_for(image)
          next if upload.nil?

          index = image[:index] + 1
          %(<figure class="ds-gallery__item#{" --tiny" if tiny?(image)}">#{image_tag(upload, image, "ds-gallery__image", index)}<figcaption>##{index}</figcaption></figure>)
        end
      items.empty? ? "" : %(<div class="ds-gallery">#{items.join}</div>)
    end

    def sample_cell(cell)
      case cell
      when nil
        %(<span class="ds-muted">null</span>)
      when true, false
        %(<code>#{cell}</code>)
      when Numeric
        h(cell)
      when Hash
        if cell.key?(:image)
          image = images.find { |entry| entry[:index] == cell[:image].to_i }
          upload = image && upload_for(image)
          if upload
            image_tag(upload, image, "ds-sample__image", cell[:image].to_i + 1)
          else
            %(<span class="ds-muted">#{h(t("media_not_copied", kind: t("media.image")))}</span>)
          end
        else
          kind = t("media.#{cell[:media]}", default: cell[:media].to_s)
          %(<span class="ds-muted">#{h(t("media_not_copied", kind: kind))}</span>)
        end
      else
        %(<span class="ds-sample__text">#{h(cell)}</span>)
      end
    end

    def render_scale
      return if scale.blank?

      items = [
        [t("scale_config"), scale[:config] && %(<code>#{h(scale[:config])}</code>)],
        [t("stat_rows"), h(fmt(scale[:rows]))],
        [t("stat_size"), h(bytes(scale[:bytes]))],
        [t("scale_download_bytes"), h(bytes(scale[:download_bytes]))],
        [t("stat_fields"), h(fmt(scale[:columns]))],
        [t("stat_features"), h(fmt(scale[:features]))],
        [t("stat_classes"), h(fmt(scale[:classes]))],
        [t("scale_missing"), h(fmt(scale[:missing_values]))],
      ]

      body = split_bar + facts(items) + split_table
      if scale[:uncounted_splits].present?
        body +=
          %(<p class="ds-muted">#{h(t("scale_uncounted", splits: scale[:uncounted_splits].join(", ")))}</p>)
      end
      body += %(<p class="ds-muted">#{h(t("scale_partial"))}</p>) if scale[:partial]

      section(:scale, t("section_scale"), body, note: scale_note)
    end

    def scale_note
      if scale[:source] == "huggingface" && ids[:hf_repo]
        key = scale[:config].present? ? "scale_note_hf_config" : "scale_note_hf"
        t(key, repo: ids[:hf_repo], config: scale[:config])
      else
        t("scale_note", source: t("scale_sources.#{scale[:source]}", default: scale[:source].to_s))
      end
    end

    def split_bar
      splits = Array(scale[:splits]).select { |split| split[:rows].to_i.positive? }
      return "" if splits.size < 2

      total = splits.sum { |split| split[:rows].to_i }
      parts = []
      legend = []
      splits.each_with_index do |split, index|
        shade = "--s#{index % SPLIT_SHADES}"
        share = (split[:rows].to_i * 100.0 / total).round(1)
        parts << %(<span class="ds-splits__part #{shade}" style="flex-grow: #{split[:rows].to_i}"></span>)
        legend << %(<li><span class="ds-splits__dot #{shade}"></span><code>#{h(split[:name])}</code> #{h(fmt(split[:rows]))} <span class="ds-muted">#{h(t("split_share", share: share))}</span></li>)
      end
      %(<div class="ds-splits" role="img" aria-label="#{h(t("splits_label"))}"><div class="ds-splits__bar">#{parts.join}</div><ul class="ds-splits__legend">#{legend.join}</ul></div>)
    end

    def split_table
      splits = Array(scale[:splits])
      return "" if splits.none? { |split| split[:bytes] || split[:estimated_rows] }

      rows =
        splits.map do |split|
          rows =
            if split[:rows] && split[:estimated_rows]
              "#{fmt(split[:rows])} #{h(t("estimated", count: fmt(split[:estimated_rows])))}"
            else
              h(fmt(split[:rows]) || "—")
            end
          [%(<code>#{h(split[:name])}</code>), rows, h(bytes(split[:bytes]) || "—")]
        end
      table([h(t("split_name")), h(t("stat_rows")), h(t("stat_size"))], rows, "splits")
    end

    def render_schema
      fields = Array(@data[:schema])
      return if fields.empty?

      rows =
        fields
          .first(MAX_SCHEMA_FIELDS)
          .map do |field|
            name_html = %(<code>#{h(field[:name])}</code>)
            name_html += " #{chip(h(t("schema_target")), "target")}" if field[:target]
            [name_html, type_badge(field[:type]), schema_details(field)]
          end

      note =
        if fields.size > MAX_SCHEMA_FIELDS
          t("schema_truncated", shown: MAX_SCHEMA_FIELDS, total: fields.size)
        end
      headers = [h(t("schema_name")), h(t("schema_type")), h(t("schema_details"))]
      section(:schema, t("section_schema"), table(headers, rows, "schema"), note: note)
    end

    def schema_details(field)
      details = []
      if field[:classes].present?
        shown =
          field[:classes].first(MAX_SCHEMA_CLASSES).map { |value| chip(h(value), "class") }.join
        total = [field[:num_classes].to_i, field[:classes].size].max
        more =
          if total > MAX_SCHEMA_CLASSES
            %( <span class="ds-muted">#{h(t("more_count", count: total))}</span>)
          else
            ""
          end
        details << %(<span class="ds-chips">#{shown}</span>#{more})
      elsif field[:num_classes]
        details << h(t("classes_count", count: field[:num_classes]))
      end
      details << h(t("schema_fields", fields: field[:fields].join(", "))) if field[:fields].present?
      if field[:languages].present?
        details << h(t("schema_languages", languages: field[:languages].join(", ")))
      end
      details.join("<br>")
    end

    def render_usage
      blocks = []
      if ids[:hf_repo]
        code = "from datasets import load_dataset\n\nds = load_dataset(#{ids[:hf_repo].to_json})"
        blocks << %(<p>#{h(t("usage_hf"))}</p><pre><code class="lang-python">#{h(code)}</code></pre>)
        if @data.dig(:extra, :hf_gated)
          blocks << %(<p class="ds-muted">#{h(t("usage_hf_gated"))}</p>)
        end
      end
      if ids[:openml_id]
        code = "import openml\n\ndataset = openml.datasets.get_dataset(#{ids[:openml_id].to_i})"
        blocks << %(<p>#{h(t("usage_openml"))}</p><pre><code class="lang-python">#{h(code)}</code></pre>)
      end
      blocks << aws_commands
      homepage = safe_url(@data[:homepage])
      if homepage
        blocks << %(<p>#{h(t("usage_homepage"))}<a #{link_attrs(homepage)}>#{h(host_label(homepage))}</a></p>)
      end
      blocks << loaders
      blocks << aws_resources
      blocks = blocks.compact_blank
      return if blocks.empty?

      section(:usage, t("section_usage", name: name), blocks.join)
    end

    def aws_commands
      commands =
        Array(@data.dig(:extra, :aws, :resources)).filter_map do |resource|
          match = resource[:arn].to_s.match(S3_BUCKET_ARN)
          "aws s3 ls --no-sign-request s3://#{match[1]}#{match[2]}" if match
        end
      commands = commands.uniq.first(MAX_AWS_COMMANDS)
      return if commands.empty?

      %(<p>#{h(t("usage_aws"))}</p><pre><code class="lang-bash">#{h(commands.join("\n"))}</code></pre>)
    end

    def loaders
      items =
        Array(@data[:loaders]).filter_map do |loader|
          href = safe_url(loader[:url])
          next if href.nil?

          frameworks =
            Array(loader[:frameworks]).map { |framework| chip(h(framework), "framework") }.join
          repo = safe_url(loader[:repo])
          repo_html =
            (
              if repo
                %(<a class="ds-loaders__repo" #{link_attrs(repo)}>#{h(t("loader_repo"))}</a>)
              else
                ""
              end
            )
          %(<li class="ds-loaders__item"><a #{link_attrs(href)}>#{h(loader_label(href))}</a><span class="ds-chips">#{frameworks}</span>#{repo_html}</li>)
        end
      return if items.empty?

      %(<p>#{h(t("loaders_intro"))}</p><ul class="ds-loaders">#{items.join}</ul>)
    end

    def aws_resources
      aws = @data.dig(:extra, :aws) || {}
      rows =
        Array(aws[:resources]).map do |resource|
          [
            h(resource[:description]),
            %(<code>#{h(resource[:arn])}</code>),
            h(resource[:region]),
            h(resource[:type]),
          ]
        end
      html = +""
      if rows.any?
        headers = [h(t("aws_resource")), "ARN", h(t("aws_region")), h(t("aws_type"))]
        html << %(<p>#{h(t("aws_resources"))}</p>#{table(headers, rows, "resources")})
      end
      if aws[:tutorials].present?
        items = aws[:tutorials].map { |tutorial| "<li>#{h(tutorial)}</li>" }.join
        html << %(<p>#{h(t("aws_tutorials"))}</p><ul class="ds-list" lang="en">#{items}</ul>)
      end
      html.presence
    end

    def render_paper
      return if paper.blank?

      authors = Array(paper[:authors])
      author_text = authors.join(", ")
      if paper[:author_count].to_i > authors.size
        author_text = t("authors_more", authors: author_text, count: paper[:author_count])
      end
      venue = [paper[:venue], paper[:year]].compact_blank.join(" · ")

      links = []
      links << button("https://doi.org/#{paper[:doi]}", "DOI #{paper[:doi]}") if paper[:doi]
      if paper[:openalex_id]
        links << button("https://openalex.org/#{paper[:openalex_id]}", "OpenAlex")
      end
      links.compact!

      body = +%(<div class="ds-paper">)
      body << %(<p class="ds-paper__title" lang="en">#{h(paper[:title])}</p>)
      body << %(<p class="ds-paper__meta" lang="en">#{h(author_text)}</p>) if author_text.present?
      body << %(<p class="ds-paper__meta" lang="en">#{h(venue)}</p>) if venue.present?
      if paper[:cited_by_count]
        body << %(<p class="ds-paper__cited">#{h(t("cited_by", count: fmt(paper[:cited_by_count])))}</p>)
      end
      body << %(<div class="ds-paper__links">#{links.join}</div>) if links.any?
      body << "</div>"
      body << citation_chart(Array(paper[:counts_by_year]))
      if @data[:bibtex].present?
        body << %(<p class="ds-paper__label">#{h(t("bibtex_label"))}</p><pre class="ds-bibtex"><code class="lang-nohighlight">#{h(@data[:bibtex])}</code></pre>)
      end

      section(:paper, t("section_paper"), body)
    end

    def citation_chart(points)
      return "" if points.size < 2

      peak = points.map { |point| point[:count].to_i }.max
      return "" if peak <= 0

      label = t("chart_label", from: points.first[:year], to: points.last[:year])
      bars =
        points.map do |point|
          height = (point[:count].to_i * 100.0 / peak).round(1)
          title = "#{point[:year]}: #{fmt(point[:count])}"
          %(<div class="ds-chart__bar" style="--ds-bar: #{height}%" title="#{h(title)}"><span class="ds-chart__fill"></span><span class="ds-chart__year">#{h(point[:year].to_s[-2..])}</span></div>)
        end
      %(<div class="ds-chart" role="img" aria-label="#{h(label)}"><p class="ds-chart__label">#{h(label)}</p><div class="ds-chart__bars">#{bars.join}</div></div>)
    end

    def render_tasks
      tasks = ordered_tasks
      return if tasks.empty?

      chips = tasks.map { |task| task_chip(task, full: true) }
      section(
        :tasks,
        t("section_tasks"),
        %(<div class="ds-chips">#{chips.join}</div>),
        note: t("tasks_note"),
      )
    end

    def render_faq
      items = DatasetFaq.new(@data).items
      return if items.empty?

      body =
        items.map do |item|
          %(<div class="ds-faq__item"><p class="ds-faq__q" role="heading" aria-level="3">#{h(item.question)}</p><p class="ds-faq__a">#{h(item.answer)}</p></div>)
        end
      section(:faq, t("section_faq", name: name), %(<div class="ds-faq">#{body.join}</div>))
    end

    def aside_license
      group = license[:group] || "unknown"
      license_name = license[:id].presence || license[:name].presence
      href = safe_url(license[:url])
      name_html =
        if license_name && href
          %(<a #{link_attrs(href)}>#{h(license_name)}</a>)
        elsif license_name
          h(license_name)
        end

      body =
        +%(<p class="ds-card__line">#{badge(t("license_badge.#{group}"), "license-#{group}", href: facet_href(:license))})
      body << %( <span class="ds-card__strong">#{name_html}</span>) if name_html
      body << "</p>"
      body << %(<p class="ds-card__text">#{h(t("license_explain.#{group}"))}</p>)
      card(t("aside_license"), body, "license")
    end

    def aside_languages
      languages = Array(@data[:languages])
      return if languages.empty?

      chips = languages.map { |language| chip(h(language)) }.join
      card(t("aside_languages"), %(<div class="ds-chips">#{chips}</div>))
    end

    def aside_aws
      aws = @data.dig(:extra, :aws) || {}
      return if aws.blank?

      body =
        facts(
          [
            [t("aws_managed_by"), h(aws[:managed_by])],
            [t("aws_update_frequency"), h(aws[:update_frequency])],
            [t("aws_publications"), h(fmt(aws[:publications]))],
          ],
        )
      if aws[:tags].present?
        body += %(<div class="ds-chips">#{aws[:tags].map { |tag| chip(h(tag)) }.join}</div>)
      end
      card(t("aside_aws"), body)
    end

    def aside_variants
      variants = Array(@data.dig(:extra, :variants))
      return if variants.empty?

      chips = variants.map { |variant| chip(h(variant)) }.join
      card(t("aside_variants"), %(<div class="ds-chips" lang="en">#{chips}</div>))
    end

    def aside_hf_configs
      configs = Array(@data.dig(:extra, :hf_configs))
      return if configs.empty?

      chips = configs.map { |config| chip(%(<code>#{h(config)}</code>)) }.join
      card(t("aside_hf_configs"), %(<div class="ds-chips">#{chips}</div>))
    end

    def aside_provenance
      description =
        if @data[:description_source] == "huggingface"
          t("prov_description_hf")
        elsif @data[:description].present?
          t("prov_description_original", source: source_label)
        end
      scale_source =
        (t("scale_sources.#{scale[:source]}", default: scale[:source].to_s) if scale[:source])

      items = [
        [t("prov_source"), h(source_label)],
        [t("prov_description"), h(description)],
        [t("prov_scale"), h(scale_source)],
        [t("prov_papers"), (h(t("prov_papers_value")) if counts[:num_papers])],
        [t("prov_citations"), (h(t("prov_citations_value")) if counts[:citation_count])],
        [t("prov_collected"), h(@data[:collected_at])],
      ]
      card(t("aside_provenance"), facts(items), "provenance")
    end

    def render_related
      cards =
        Array(@data[:related]).map do |related|
          meta =
            [
              TagManager.theme_name(related),
              related[:introduced_year],
              (t("rows_count", count: fmt(related[:rows])) if related[:rows]),
              (t("papers_count", count: fmt(related[:num_papers])) if related[:num_papers]),
            ].compact_blank.map { |value| h(value) }.join(" · ")
          summary =
            if related[:summary].present?
              %(<span class="ds-related__summary" lang="en">#{h(related[:summary].to_s.truncate(160))}</span>)
            end
          meta_html = meta.present? ? %(<span class="ds-related__meta">#{meta}</span>) : ""
          %(<a class="ds-related__card" href="#{h("#{Discourse.base_path}/datasets/#{related[:slug]}")}"><span class="ds-related__name">#{h(related[:name])}</span>#{meta_html}#{summary}</a>)
        end
      return if cards.empty?

      section(
        :related,
        t("section_related", name: name),
        %(<div class="ds-related">#{cards.join}</div>),
      )
    end

    def render_footer
      parts = []
      if page_url
        parts << %(#{h(t("footer_source", site: host_label(page_url)))} <a href="#{h(page_url)}" target="_blank" rel="noopener">#{h(t("footer_view"))}</a>)
      end
      parts << h(t("footer_collected", date: @data[:collected_at])) if @data[:collected_at]
      return if parts.empty?

      %(<footer class="ds-footer"><p>#{parts.join(" · ")}</p></footer>)
    end
  end
end
